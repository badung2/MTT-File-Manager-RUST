//! Installed-only, current-user resident login registration.
//!
//! The scheduler action and script are compiled into the elevated app. No
//! downloaded script, mutable settings path or portable payload can become a
//! privileged logon command.
use base64::Engine;
use rusqlite::OptionalExtension;
use std::ffi::OsString;
use std::io::Write;
use std::os::windows::ffi::OsStringExt;
use std::os::windows::fs::MetadataExt;
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use windows::core::{w, PCWSTR};
use windows::Win32::Foundation::{HANDLE, HWND};
use windows::Win32::System::Com::CoTaskMemFree;
use windows::Win32::UI::WindowsAndMessaging::{GetPropW, IsWindowVisible, RemovePropW, SetPropW};
use windows::Win32::System::Threading::CREATE_NO_WINDOW;
use windows::Win32::UI::Shell::{FOLDERID_ProgramFiles, KF_FLAG_DEFAULT, SHGetKnownFolderPath};

mod lock;

const SCRIPT: &str = include_str!("../../../installer/resident_startup.ps1");
const TIMEOUT: Duration = Duration::from_secs(18);
static TASK_OPERATION: Mutex<()> = Mutex::new(());

// Shared with local Windows Winit visibility/flag updates. Scope this marker
// to one HWND, not a process or a global setting. The OS removes properties
// with their window; actual user-initiated show releases it.
const INITIAL_VISIBILITY_HOLD: PCWSTR = w!("MTT.FileManager.ResidentInitialVisibilityHold");

/// Install only while the protected login root is still natively hidden.
pub fn hold_initial_visibility(hwnd: HWND) -> bool {
    if hwnd.is_invalid() || unsafe { IsWindowVisible(hwnd) }.as_bool() {
        return false;
    }
    hold_resident_visibility(hwnd)
}

/// The live root's native hide path sets the same hold *before* SW_HIDE.
/// A queued Winit visibility/geometry update must not show that root again.
pub(crate) fn hold_resident_visibility(hwnd: HWND) -> bool {
    if hwnd.is_invalid() { return false; }
    unsafe {
        SetPropW(
            hwnd,
            INITIAL_VISIBILITY_HOLD,
            Some(HANDLE(std::ptr::dangling_mut::<u8>().cast())),
        )
        .is_ok()
    }
}

pub(crate) fn initial_visibility_held(hwnd: HWND) -> bool {
    !hwnd.is_invalid() && !unsafe { GetPropW(hwnd, INITIAL_VISIBILITY_HOLD) }.is_invalid()
}

pub(crate) fn release_initial_visibility(hwnd: HWND) {
    if initial_visibility_held(hwnd) {
        unsafe { let _ = RemovePropW(hwnd, INITIAL_VISIBILITY_HOLD); }
    }
}

fn installed_program_files() -> Option<PathBuf> {
    let raw =
        unsafe { SHGetKnownFolderPath(&FOLDERID_ProgramFiles, KF_FLAG_DEFAULT, None).ok()? };
    if raw.0.is_null() {
        return None;
    }
    let program_files = unsafe {
        let mut len = 0;
        while *raw.0.add(len) != 0 {
            len += 1;
        }
        let value = PathBuf::from(OsString::from_wide(std::slice::from_raw_parts(raw.0, len)));
        CoTaskMemFree(Some(raw.0.cast()));
        value
    };
    Some(program_files)
}

fn same_path(a: &Path, b: &Path) -> bool {
    a.to_string_lossy().eq_ignore_ascii_case(&b.to_string_lossy())
}

fn installed_executables(program_files: &Path) -> [PathBuf; 2] {
    [
        program_files.join("BD Explorer").join("BDExplorer.exe"),
        program_files.join("MTT File Manager").join("mtt-file-manager.exe"),
    ]
}

fn matching_installed_executable(program_files: &Path, current: &Path) -> Option<PathBuf> {
    installed_executables(program_files)
        .into_iter()
        .find(|expected| same_path(expected, current))
}

fn exact_install() -> Option<PathBuf> {
    // Written only after the installer has validated its protected directory.
    super::installer_language::read_installer_installation_generation()
        .filter(|value| !value.trim().is_empty())?;
    let program_files = installed_program_files()?;
    let current = std::env::current_exe().ok()?;
    let expected = matching_installed_executable(&program_files, &current)?;
    let actual = current.canonicalize().ok()?;
    if !same_path(&actual, &expected.canonicalize().ok()?) {
        return None;
    }
    // The embedded administrative helper also audits all owners and ACLs
    // before registering a task. The lightweight launch check rejects even
    // an exact-looking executable reached through a reparse point.
    for ancestor in expected.ancestors() {
        if ancestor.as_os_str().is_empty() {
            continue;
        }
        if std::fs::symlink_metadata(ancestor).ok()?.file_attributes() & 0x400 != 0 {
            return None;
        }
    }
    Some(expected)
}

/// Fast installation identity check for GUI startup/toggles. The task operation
/// independently validates protection and the caller's exact interactive user.
pub fn is_protected_install() -> bool {
    exact_install().is_some()
}

/// Only the new protected install can migrate its exact prior installed path.
/// Portable copies and arbitrary renamed executable paths receive no authority.
pub(crate) fn branded_install_migration_pair() -> Option<(PathBuf, PathBuf)> {
    let [branded, legacy] = installed_executables(&installed_program_files()?);
    if !same_path(&exact_install()?, &branded) {
        return None;
    }
    Some((legacy, branded))
}

fn encoded_embedded_command() -> Result<String, String> {
    // Keep a fixed compiled-in script, not a file from the filesystem or user
    // environment. Compress its static contents to stay under Win32 argv's
    // length limit as the exact legacy task migration checks grow.
    let script = SCRIPT.replace("\r\n", "\n");
    let mut encoder = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
    encoder.write_all(script.as_bytes()).map_err(|error| error.to_string())?;
    let compressed = base64::engine::general_purpose::STANDARD.encode(
        encoder.finish().map_err(|error| error.to_string())?,
    );
    let bootstrap = format!(
        concat!(
            "$m=[IO.MemoryStream]::new([Convert]::FromBase64String('{compressed}'));",
            "$g=[IO.Compression.GZipStream]::new($m,[IO.Compression.CompressionMode]::Decompress);",
            "$r=[IO.StreamReader]::new($g,[Text.Encoding]::UTF8);",
            "try {{ & ([ScriptBlock]::Create($r.ReadToEnd())) }} finally {{ $r.Dispose() }}"
        ),
        compressed = compressed
    );
    let encoded = base64::engine::general_purpose::STANDARD.encode(
        bootstrap.encode_utf16().flat_map(u16::to_le_bytes).collect::<Vec<_>>(),
    );
    if encoded.len() > 30_000 {
        return Err("Resident startup helper exceeds the safe process argument limit.".into());
    }
    Ok(encoded)
}

fn run(mode: &'static str) -> Result<(), String> {
    let executable = exact_install()
        .ok_or_else(|| "Resident login startup is available only for the installed BD Explorer.".to_string())?;
    let _serial = TASK_OPERATION.lock().map_err(|error| error.to_string())?;
    let system = super::command_prompt::system_directory().map_err(|error| error.to_string())?;
    let powershell_dir = system.join("WindowsPowerShell").join("v1.0");
    let powershell = powershell_dir.join("powershell.exe");
    let encoded = encoded_embedded_command()?;
    let mut process = Command::new(powershell)
        .args(["-NoLogo", "-NoProfile", "-NonInteractive", "-EncodedCommand", &encoded])
        .env("BD_EXPLORER_RESIDENT_MODE", mode)
        .env("BD_EXPLORER_RESIDENT_EXE", executable)
        // Never auto-load a PowerShell module or executable from a user's path.
        .env("PSModulePath", powershell_dir.join("Modules"))
        .env("PATH", system.as_os_str())
        .current_dir(&system)
        .creation_flags(CREATE_NO_WINDOW.0)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|error| error.to_string())?;
    let deadline = Instant::now() + TIMEOUT;
    loop {
        match process.try_wait() {
            Ok(Some(_)) => break,
            Ok(None) if Instant::now() < deadline => {
                std::thread::sleep(Duration::from_millis(50));
            }
            Ok(None) => {
                let _ = process.kill();
                let _ = process.wait();
                return Err("Windows Task Scheduler did not respond within 18 seconds.".into());
            }
            Err(error) => {
                let _ = process.kill();
                let _ = process.wait();
                return Err(error.to_string());
            }
        }
    }
    let output = process.wait_with_output().map_err(|error| error.to_string())?;
    if output.status.success() {
        return Ok(());
    }
    let stderr = String::from_utf8_lossy(&output.stderr);
    let stdout = String::from_utf8_lossy(&output.stdout);
    let detail = stderr.trim().lines().chain(stdout.trim().lines())
        .filter(|line| !line.is_empty())
        .take(3).collect::<Vec<_>>().join(" ");
    Err(format!("Resident login startup failed ({:?}): {}",
        output.status.code(), detail.chars().take(600).collect::<String>()))
}

/// Blocking. The GUI must call this on a worker, not its window thread.
/// Disabling unregisters future logon activation by disabling the owned task;
/// it does not stop a currently running resident process.
pub fn set_enabled(enabled: bool) -> Result<(), String> {
    run(if enabled { "Enable" } else { "Disable" })
}

fn installed_preference_at(path: &Path) -> Result<bool, String> {
    if !path.try_exists().map_err(|error| error.to_string())? {
        return Ok(true); // Fresh installation: always resident by default.
    }
    let db = rusqlite::Connection::open_with_flags(
        path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
    ).map_err(|error| error.to_string())?;
    db.busy_timeout(Duration::from_secs(2)).map_err(|error| error.to_string())?;
    // Do not turn on an auto-start when a present database could not be read.
    let value: Option<String> = db.query_row(
        "SELECT value FROM user_preferences WHERE key='minimize_to_tray'",
        [], |row| row.get(0),
    ).optional().map_err(|error| error.to_string())?;
    Ok(value.as_deref().is_none_or(|value| value == "true"))
}

/// Strict startup preference check: missing is ON, any stored OFF is retained,
/// and unreadable data is an error. Older MTT also persisted its default OFF.
pub fn installed_preference_enabled() -> Result<bool, String> {
    let path = dirs::data_local_dir()
        .ok_or_else(|| "Local app data directory is unavailable.".to_string())?
        .join("MTT-File-Manager").join("state").join("app_state.db");
    installed_preference_at(&path)
}

/// Hold the exact user's protected, cross-process mutex around preference read,
/// scheduler update and DB write/rollback. Do not call the installer wrappers
/// while holding it; they acquire the same lock themselves.
pub fn with_preference_lock<T>(operation: impl FnOnce() -> Result<T, String>) -> Result<T, String> {
    let _lock = lock::PreferenceLock::acquire()?;
    operation()
}

/// Installer-only headless operation; honor the previously stored preference.
pub fn sync_installed_preference() -> Result<(), String> {
    with_preference_lock(|| set_enabled(installed_preference_enabled()?))
}

/// The elevated uninstaller removes only registrations that match the product,
/// exact protected action, and owning SID.
pub fn remove_installed_tasks() -> Result<(), String> {
    with_preference_lock(|| run("Uninstall"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exact_installed_paths_only_accept_canonical_name_pairs() {
        let root = Path::new(r"C:\Program Files");
        for candidate in [
            r"C:\Program Files\BD Explorer\BDExplorer.exe",
            r"c:\program files\MTT File Manager\MTT-FILE-MANAGER.EXE",
        ] {
            assert!(matching_installed_executable(root, Path::new(candidate)).is_some());
        }
        for candidate in [
            r"C:\Program Files\BD Explorer\mtt-file-manager.exe",
            r"C:\Program Files\MTT File Manager\BDExplorer.exe",
            r"C:\Program Files\BD Explorer\nested\BDExplorer.exe",
            r"C:\Program Files Malicious\BD Explorer\BDExplorer.exe",
            r"C:\Users\Admin\BDExplorer.exe",
        ] {
            assert!(matching_installed_executable(root, Path::new(candidate)).is_none());
        }
    }

    #[test]
    fn compressed_task_helper_round_trips_exact_compiled_script_and_fits_argv() {
        use std::io::Read;
        let encoded = encoded_embedded_command().unwrap();
        assert!(encoded.len() < 30_000);
        let command = base64::engine::general_purpose::STANDARD.decode(encoded).unwrap();
        let units: Vec<_> = command.chunks_exact(2).map(|b| u16::from_le_bytes([b[0], b[1]])).collect();
        let command = String::from_utf16(&units).unwrap();
        let payload = command.split("'").nth(1).unwrap();
        let bytes = base64::engine::general_purpose::STANDARD.decode(payload).unwrap();
        let mut script = String::new();
        flate2::read::GzDecoder::new(bytes.as_slice()).read_to_string(&mut script).unwrap();
        assert_eq!(script, SCRIPT.replace("\r\n", "\n"));
    }

    #[test]
    fn resident_startup_defaults_on_preserves_off_and_fails_closed_on_corrupt_profile() {
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("state.db");
        assert!(installed_preference_at(&path).unwrap());
        {
            let db = rusqlite::Connection::open(&path).unwrap();
            db.execute("CREATE TABLE user_preferences (key TEXT PRIMARY KEY, value TEXT)", []).unwrap();
            assert!(installed_preference_at(&path).unwrap());
            db.execute("INSERT INTO user_preferences VALUES ('minimize_to_tray','false')", []).unwrap();
            assert!(!installed_preference_at(&path).unwrap());
            db.execute("UPDATE user_preferences SET value='true'", []).unwrap();
            assert!(installed_preference_at(&path).unwrap());
        }
        std::fs::write(&path, b"not a database").unwrap();
        assert!(installed_preference_at(&path).is_err());
    }

    #[test]
    fn initial_visibility_hold_is_exact_window_scoped_and_releases() {
        use windows::Win32::UI::WindowsAndMessaging::{
            CreateWindowExW, DestroyWindow, IsWindowVisible, ShowWindow, SW_HIDE,
            SW_SHOWNOACTIVATE, WINDOW_EX_STYLE, WS_OVERLAPPEDWINDOW,
        };
        struct TestWindow(HWND);
        impl Drop for TestWindow {
            fn drop(&mut self) { unsafe { let _ = DestroyWindow(self.0); } }
        }
        let make = || TestWindow(unsafe {
            CreateWindowExW(
                WINDOW_EX_STYLE::default(), w!("STATIC"), w!("Resident visibility test"),
                WS_OVERLAPPEDWINDOW, 0, 0, 100, 100, None, None, None, None,
            ).unwrap()
        });
        let a = make();
        let b = make();
        assert!(!unsafe { IsWindowVisible(a.0) }.as_bool());
        assert!(!initial_visibility_held(a.0));
        assert!(hold_initial_visibility(a.0));
        assert!(initial_visibility_held(a.0));
        assert!(!initial_visibility_held(b.0));
        release_initial_visibility(a.0);
        release_initial_visibility(a.0);
        assert!(!initial_visibility_held(a.0));
        assert!(!initial_visibility_held(b.0));

        // A live tray-root hold can be acquired before native hide, while
        // the protected login-only API still refuses an already visible root.
        unsafe { let _ = ShowWindow(a.0, SW_SHOWNOACTIVATE); }
        assert!(unsafe { IsWindowVisible(a.0) }.as_bool());
        assert!(!hold_initial_visibility(a.0));
        assert!(hold_resident_visibility(a.0));
        assert!(initial_visibility_held(a.0));
        assert!(!initial_visibility_held(b.0));
        unsafe { let _ = ShowWindow(a.0, SW_HIDE); }
        assert!(!unsafe { IsWindowVisible(a.0) }.as_bool());
        assert!(initial_visibility_held(a.0));
        release_initial_visibility(a.0);
        assert!(!initial_visibility_held(a.0));
    }

    #[test]
    fn embedded_login_helper_fits_bounded_windows_command_line() {
        let encoded_len = encoded_embedded_command().expect("compiled resident helper must fit the process argument limit").len();
        assert!(encoded_len <= 30_000);
    }
}
