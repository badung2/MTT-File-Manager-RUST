#![cfg(all(windows, feature = "argus-experiment"))]

use eframe::egui;
use sha2::{Digest, Sha256};
use std::{
    fs::{self, File},
    io::{self, Read, Write},
    os::windows::ffi::OsStrExt,
    path::PathBuf,
    process::{Child, Command, Stdio},
    sync::{
        mpsc::{self, Receiver, Sender, TryRecvError},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};
use windows::{
    core::{w, BOOL, PCWSTR},
    Win32::{
        Foundation::{LocalFree, HLOCAL, HWND, LPARAM, WPARAM},
        Security::{
            Authorization::{ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1},
            PSECURITY_DESCRIPTOR, SECURITY_ATTRIBUTES,
        },
        Storage::FileSystem::CreateDirectoryW,
        System::{
            Com::{CoCreateGuid, CoTaskMemFree},
            SystemInformation::GetSystemDirectoryW,
            Threading::{AttachThreadInput, GetCurrentThreadId},
        },
        UI::{
            HiDpi::{AreDpiAwarenessContextsEqual, GetWindowDpiAwarenessContext},
            Input::KeyboardAndMouse::SetFocus,
            Shell::{SHGetKnownFolderPath, FOLDERID_ProgramData, KF_FLAG_DEFAULT},
            WindowsAndMessaging::*,
        },
    },
};

const X64_HASH: &str = "812d1f60254ccd0c14a24a18b55605aa0f109dde2b6a08b99feb15e0d8238a54";
const ARM64_HASH: &str = "b8ade7ec7317ece340038a92fa12fac32d272f2c6bbb7e1ed6c2bc832b884712";
// The installer variant is built from the checked-in, AGPL Argus patch.
// CI passes its exact SHA-256 to rustc, never from a runtime manifest or
// user-selected path. Official portable builds remain a separate allowlist.
const X64_EMBEDDED_HASH: Option<&str> = option_env!("BD_EXPLORER_EMBEDDED_ARGUS_SHA256");

fn is_embedded_bundle(hash: &str) -> bool {
    cfg!(target_arch = "x86_64")
        && X64_EMBEDDED_HASH.is_some_and(|expected| expected.eq_ignore_ascii_case(hash))
}
const ID: &str = "dev.argus.taskmanager.mtt";
const PREF: &str = "argus_portable_executable";
const PREWARM_DELAY: Duration = Duration::from_millis(400);

// Elevated Argus must not load an executable, adjacent DLL, or profile from
// the launching user's writable Temp directory. Allocate a new private
// directory with its final ACL, never reopen a pre-existing named directory.
struct ArgusDirectory(PathBuf);

impl ArgusDirectory {
    fn create() -> io::Result<(Self, String)> {
        let base = unsafe {
            let path = SHGetKnownFolderPath(&FOLDERID_ProgramData, KF_FLAG_DEFAULT, None)
                .map_err(io::Error::other)?;
            use std::os::windows::ffi::OsStringExt;
            let base = PathBuf::from(std::ffi::OsString::from_wide(path.as_wide()));
            CoTaskMemFree(Some(path.0.cast()));
            base
        };
        let id = unsafe { CoCreateGuid() }.map_err(io::Error::other)?.to_u128();
        let suffix = format!("{id:032x}");
        let path = base.join(format!("mtt-argus-{suffix}"));
        let wide: Vec<_> = path.as_os_str().encode_wide().chain(Some(0)).collect();
        let mut descriptor = PSECURITY_DESCRIPTOR::default();
        unsafe {
            ConvertStringSecurityDescriptorToSecurityDescriptorW(
                w!("O:BAD:P(A;OICI;FA;;;BA)(A;OICI;FA;;;SY)(A;OICI;RC;;;S-1-3-4)"),
                SDDL_REVISION_1,
                &mut descriptor,
                None,
            )
            .map_err(io::Error::other)?;
            let attributes = SECURITY_ATTRIBUTES {
                nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
                lpSecurityDescriptor: descriptor.0,
                bInheritHandle: false.into(),
            };
            let created = CreateDirectoryW(PCWSTR(wide.as_ptr()), Some(&attributes));
            let _ = LocalFree(Some(HLOCAL(descriptor.0)));
            created.map_err(io::Error::other)?;
        }
        Ok((Self(path), suffix))
    }
}

impl Drop for ArgusDirectory {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn system_directory() -> io::Result<PathBuf> {
    let mut buffer = [0u16; 32768];
    let count = unsafe { GetSystemDirectoryW(Some(&mut buffer)) } as usize;
    if count == 0 || count >= buffer.len() {
        return Err(io::Error::other("Unable to resolve the Windows system directory"));
    }
    use std::os::windows::ffi::OsStringExt;
    Ok(std::ffi::OsString::from_wide(&buffer[..count]).into())
}

struct OwnedArgus {
    child: Child,
    _directory: ArgusDirectory,
}

impl OwnedArgus {
    fn launch(
        path: PathBuf,
        cancelled: &Mutex<bool>,
        sender: &Sender<io::Result<Self>>,
    ) -> io::Result<()> {
        let (directory, suffix) = ArgusDirectory::create()?;
        let executable = directory.0.join("argus.exe");
        let mut source = File::open(path)?;
        let mut dest = File::create(&executable)?;
        let mut sha = Sha256::new();
        let mut data = [0u8; 32 * 1024];
        let mut size = 0;
        loop {
            let count = source.read(&mut data)?;
            if count == 0 {
                break;
            }
            size += count;
            if size > 64 * 1024 * 1024 {
                return Err(io::Error::other("Not a supported Argus portable executable"));
            }
            sha.update(&data[..count]);
            dest.write_all(&data[..count])?;
        }
        drop(dest);
        let expected = if cfg!(target_arch = "aarch64") {
            ARM64_HASH
        } else {
            X64_HASH
        };
        let actual = format!("{:x}", sha.finalize());
        let embedded_bundle = is_embedded_bundle(&actual);
        if !embedded_bundle && actual != expected {
            return Err(io::Error::other("Argus v0.10.1 trusted executable SHA-256 mismatch"));
        }

        let roaming = directory.0.join("roaming");
        let local = directory.0.join("local");
        // --identifier controls the single-instance lock as well as the data dir.
        let identifier = format!("{ID}.{suffix}");
        let profile = roaming.join(&identifier);
        fs::create_dir_all(&profile)?;
        fs::create_dir_all(&local)?;
        fs::write(
            profile.join("settings.json"),
            r#"{"onboarding":999,"seenVersion":"0.10.1","closeToTray":false,"trayVisible":false,"trayCard":false,"hotkeyEnabled":false,"updateCheck":false,"updateNotify":false}"#,
        )?;
        // Only hold the gate for OS process creation, job assignment and
        // ownership handoff. Closing MTT during a slow copy/hash never waits
        // for that work and the worker will not launch afterwards. Closing
        // during CreateProcess cannot exit before the child is accounted for.
        let permit = cancelled.lock().unwrap_or_else(|e| e.into_inner());
        if *permit {
            return Ok(());
        }
        let mut command = Command::new(executable);
        command.args(["--identifier", &identifier, "--opaque-window", "--hidden"]);
        if embedded_bundle {
            command.arg("--bd-explorer-embedded");
        }
        let child = command
            .current_dir(&directory.0)
            .env("PATH", system_directory()?)
            .env("TEMP", &directory.0)
            .env("TMP", &directory.0)
            .env("APPDATA", roaming)
            .env("LOCALAPPDATA", local)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()?;
        // MTT can use process::exit or forced teardown, so do not rely on Drop alone.
        let owned = Self { child, _directory: directory };
        crate::viewer_processes::assign_to_job(&owned.child);
        // The exact OwnedArgus is either received or dropped while this gate
        // is held. Drop kills it even if nested Job Object assignment failed.
        let _ = sender.send(Ok(owned));
        Ok(())
    }

    fn shutdown(&mut self) {
        let deadline = Instant::now() + Duration::from_millis(800);
        while self.child.try_wait().ok().flatten().is_none() && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(20));
        }
    }
}

impl Drop for OwnedArgus {
    fn drop(&mut self) {
        if self.child.try_wait().ok().flatten().is_none() {
            // Kill only the process handle created by this tab if WM_CLOSE did not complete.
            let _ = self.child.kill();
            let _ = self.child.wait();
        }
    }
}

#[derive(Default)]
pub(crate) struct ArgusTab {
    pub open: bool,
    pub selected: bool,
    executable: Option<PathBuf>,
    checked_bundle: bool,
    prewarm_at: Option<Instant>,
    bundled: bool,
    started: Option<Instant>,
    pending: Option<Receiver<io::Result<OwnedArgus>>>,
    pending_cancel: Option<Arc<Mutex<bool>>>,
    process: Option<OwnedArgus>,
    deadline: Option<Instant>,
    panel: Option<HWND>,
    child: Option<HWND>,
    position: Option<(i32, i32, i32, i32)>,
    visible: bool,
    error: Option<String>,
}

impl ArgusTab {
    // The automatic launch is deliberately delayed until MTT has shown and
    // completed a frame. An explicit task-manager action can start it at once.
    pub fn schedule_prewarm(&mut self, ctx: &egui::Context, ui_ready: bool) {
        self.schedule_prewarm_inner(ctx, ui_ready, "MTT visible");
    }

    pub fn schedule_resident_prewarm(&mut self, ctx: &egui::Context) {
        self.schedule_prewarm_inner(ctx, true, "MTT resident hidden");
    }

    fn schedule_prewarm_inner(&mut self, ctx: &egui::Context, ui_ready: bool, readiness: &str) {
        if self.checked_bundle {
            return;
        }
        if !ui_ready {
            self.prewarm_at = None;
            return;
        }
        let now = Instant::now();
        let due = *self.prewarm_at.get_or_insert_with(|| {
            log::info!("[Argus] {}; prewarming after {} ms", readiness, PREWARM_DELAY.as_millis());
            now + PREWARM_DELAY
        });
        if now < due {
            ctx.request_repaint_after(due - now);
            return;
        }
        self.prewarm(ctx);
    }

    fn prewarm(&mut self, ctx: &egui::Context) {
        if self.checked_bundle {
            return;
        }
        self.checked_bundle = true;
        self.prewarm_at = None;
        let bundled = std::env::current_exe().ok().and_then(|exe| {
            exe.parent().map(|parent| parent.join("argus").join("Argus.exe"))
        });
        if let Some(path) = bundled.filter(|path| path.is_file()) {
            self.bundled = true;
            self.executable = Some(path);
            self.launch(ctx);
        }
    }

    fn launch(&mut self, ctx: &egui::Context) {
        let Some(path) = self.executable.clone() else { return };
        self.error = None;
        let now = Instant::now();
        self.started = Some(now);
        self.deadline = Some(now + Duration::from_secs(15));
        let (tx, rx) = mpsc::channel();
        self.pending = Some(rx);
        let cancelled = Arc::new(Mutex::new(false));
        self.pending_cancel = Some(Arc::clone(&cancelled));
        let ctx = ctx.clone();
        if let Err(error) = std::thread::Builder::new()
            .name("mtt-argus-start".into())
            .spawn(move || {
                if let Err(error) = OwnedArgus::launch(path, &cancelled, &tx) {
                    let _ = tx.send(Err(error));
                }
                ctx.request_repaint();
            })
        {
            self.fail(error.to_string());
        }
    }

    fn fail(&mut self, error: impl Into<String>) {
        log::warn!("[Argus] {}", error.into());
        self.error = Some(rust_i18n::t!("tabs.argus_error").to_string());
        if !self.bundled {
            self.executable = None;
        }
        self.stop(false);
    }

    pub fn prepare(
        &mut self,
        ctx: &egui::Context,
        parent: Option<HWND>,
        db: &crate::infrastructure::app_state_db::AppStateDb,
    ) {
        self.prepare_inner(ctx, parent, db, true);
    }

    pub fn prepare_hidden(
        &mut self,
        ctx: &egui::Context,
        parent: Option<HWND>,
        db: &crate::infrastructure::app_state_db::AppStateDb,
    ) {
        self.prepare_inner(ctx, parent, db, false);
    }

    fn prepare_inner(
        &mut self,
        ctx: &egui::Context,
        parent: Option<HWND>,
        db: &crate::infrastructure::app_state_db::AppStateDb,
        repaint_selected: bool,
    ) {
        if !self.selected && self.deadline.is_none() {
            return;
        }
        if let Some(rx) = &self.pending {
            match rx.try_recv() {
                Ok(Ok(process)) => {
                    self.process = Some(process);
                    self.pending = None;
                    self.pending_cancel = None;
                }
                Ok(Err(error)) => self.fail(error.to_string()),
                Err(TryRecvError::Disconnected) => self.fail("Argus launch worker stopped"),
                Err(TryRecvError::Empty) => {}
            }
        }
        if let Some(process) = self.process.as_mut() {
            if process.child.try_wait().ok().flatten().is_some() {
                self.fail("Argus exited");
            }
        }
        if self.child.is_some_and(|child| !unsafe { IsWindow(Some(child)) }.as_bool()) {
            self.fail("Argus closed its window");
        }
        if self.child.is_none() {
            if let (Some(parent), Some(process)) = (parent, &self.process) {
                if let Some(child) = find_process_window(process.child.id()) {
                    if let Err(error) = self.attach(parent, child) {
                        self.fail(error);
                    } else {
                        if let Some(started) = self.started {
                            log::info!("[Argus] embedded hidden after {} ms", started.elapsed().as_millis());
                        }
                        if !self.bundled {
                            if let Some(path) = self.executable.as_deref().and_then(std::path::Path::to_str) {
                                let _ = db.try_set_preference(PREF, path);
                            }
                        }
                    }
                }
            }
        }
        if self.child.is_none() && self.error.is_none() && self.deadline.is_some_and(|end| end <= Instant::now()) {
            self.fail("No Argus window became ready in 15 seconds");
        }
        if self.deadline.is_some() {
            ctx.request_repaint_after(Duration::from_millis(50));
        } else if repaint_selected && self.selected && self.child.is_some() {
            ctx.request_repaint_after(Duration::from_millis(750));
        }
    }

    pub fn show(&mut self, ui: &mut egui::Ui, blocked: bool) {
        let area = ui.available_rect_before_wrap();
        if blocked || !area.is_positive() {
            self.hide();
        } else if let (Some(panel), Some(child)) = (self.panel, self.child) {
            let p = ui.ctx().pixels_per_point();
            let left = (area.left() * p).round() as i32;
            let top = (area.top() * p).round() as i32;
            let width = (area.right() * p).round() as i32 - left;
            let height = (area.bottom() * p).round() as i32 - top;
            let position = (left, top, width, height);
            if self.position != Some(position) {
                unsafe {
                    let flags = SWP_NOACTIVATE | SWP_NOZORDER;
                    let _ = SetWindowPos(panel, None, left, top, width, height, flags);
                    let _ = SetWindowPos(child, None, 0, 0, width, height, flags | SWP_ASYNCWINDOWPOS | SWP_FRAMECHANGED);
                }
                self.position = Some(position);
            }
            if !self.visible {
                unsafe {
                    let _ = ShowWindow(panel, SW_SHOWNOACTIVATE);
                    let _ = ShowWindowAsync(child, SW_SHOWNOACTIVATE);
                }
                self.visible = true;
                focus(child);
            }
        }
        if self.child.is_none() {
            ui.centered_and_justified(|ui| {
                if let Some(error) = &self.error {
                    ui.label(error);
                } else {
                    ui.spinner();
                }
            });
        }
    }

    fn attach(&mut self, parent: HWND, child: HWND) -> Result<(), String> {
        let panel = match self.panel {
            Some(panel) => panel,
            None => {
                let panel = unsafe {
                    CreateWindowExW(
                        WINDOW_EX_STYLE::default(), w!("static"), w!(""),
                        WS_CHILD | WS_CLIPCHILDREN | WS_CLIPSIBLINGS,
                        0, 0, 1, 1, Some(parent), None, None, None,
                    )
                }.map_err(|e| e.to_string())?;
                self.panel = Some(panel);
                panel
            }
        };
        let equal = unsafe {
            AreDpiAwarenessContextsEqual(GetWindowDpiAwarenessContext(panel), GetWindowDpiAwarenessContext(child)).as_bool()
        };
        if !equal {
            return Err("MTT and Argus DPI awareness do not match".into());
        }
        unsafe {
            let style = GetWindowLongPtrW(child, GWL_STYLE) as u32;
            let decorations = WS_POPUP | WS_CAPTION | WS_THICKFRAME | WS_SYSMENU | WS_MINIMIZEBOX | WS_MAXIMIZEBOX;
            SetWindowLongPtrW(child, GWL_STYLE, ((style & !decorations.0) | WS_CHILD.0) as isize);
            let extended = GetWindowLongPtrW(child, GWL_EXSTYLE) as u32;
            SetWindowLongPtrW(child, GWL_EXSTYLE, ((extended & !WS_EX_APPWINDOW.0) | WS_EX_TOOLWINDOW.0) as isize);
            let _ = SetParent(child, Some(panel));
            if GetParent(child).ok() != Some(panel) {
                return Err("Windows rejected Argus reparenting".into());
            }
            let current_state = SendMessageW(panel, WM_QUERYUISTATE, None, None).0 as usize & 3;
            let _ = PostMessageW(Some(child), WM_CHANGEUISTATE, WPARAM((3 << 16) | 2), LPARAM(0));
            if current_state != 0 {
                let _ = PostMessageW(Some(child), WM_CHANGEUISTATE, WPARAM((current_state << 16) | 1), LPARAM(0));
            }
        }
        self.child = Some(child);
        self.position = None;
        self.deadline = None;
        Ok(())
    }

    pub fn hide(&mut self) {
        if let Some(panel) = self.panel.filter(|_| self.visible) {
            unsafe { let _ = ShowWindow(panel, SW_HIDE); }
        }
        self.visible = false;
    }

    pub fn hide_for_exit(&mut self) {
        self.hide();
        if let Some(process) = self.process.as_mut() {
            if matches!(process.child.try_wait(), Ok(None)) {
                crate::ui::app::lifecycle::hide_process_windows(process.child.id());
            }
        }
    }

    pub fn shutdown_now(&mut self) {
        self.stop(true);
    }

    pub fn close(&mut self) {
        self.open = false;
        self.selected = false;
        // Keep the already prepared bundled instance for the next click.
        // Portable manual selection retains its close-on-tab-close behavior.
        if self.bundled {
            self.hide();
        } else {
            self.stop(false);
        }
    }

    fn stop(&mut self, wait: bool) {
        self.hide();
        if let Some(cancelled) = self.pending_cancel.take() {
            let mut cancelled = cancelled.lock().unwrap_or_else(|e| e.into_inner());
            *cancelled = true;
            // A value sent just before cancellation is owned by this receiver;
            // dropping it also runs OwnedArgus::drop before MTT may exit.
            self.pending = None;
        } else {
            self.pending = None;
        }
        self.deadline = None;
        let child = self.child.take();
        if let Some(mut process) = self.process.take() {
            if let Some(child) = child.filter(|h| owner(*h) == process.child.id()) {
                unsafe { let _ = PostMessageW(Some(child), WM_CLOSE, WPARAM(0), LPARAM(0)); }
            }
            if wait {
                process.shutdown();
            } else {
                let _ = std::thread::Builder::new().name("mtt-argus-stop".into()).spawn(move || process.shutdown());
            }
        }
    }
}

impl Drop for ArgusTab {
    fn drop(&mut self) {
        self.stop(true);
        if let Some(panel) = self.panel.take() {
            unsafe { let _ = DestroyWindow(panel); }
        }
    }
}

fn owner(hwnd: HWND) -> u32 {
    let mut pid = 0;
    unsafe { GetWindowThreadProcessId(hwnd, Some(&mut pid)); }
    pid
}

fn find_process_window(pid: u32) -> Option<HWND> {
    struct Target(u32, Option<HWND>);
    unsafe extern "system" fn check(hwnd: HWND, param: LPARAM) -> BOOL {
        let target = unsafe { &mut *(param.0 as *mut Target) };
        // The pinned Argus GPUI build has a separate PlatformWindow helper.
        // Match its real, initialized main window even while it is hidden.
        let mut class = [0u16; 64];
        let main = owner(hwnd) == target.0 && unsafe {
            let count = GetClassNameW(hwnd, &mut class).max(0) as usize;
            class.get(..count) == Some(w!("Zed::Window").as_wide())
                && GetWindowTextLengthW(hwnd) > 0
                && GetWindow(hwnd, GW_OWNER).is_err()
        };
        if main {
            target.1 = Some(hwnd);
            false.into()
        } else {
            true.into()
        }
    }
    let mut target = Target(pid, None);
    unsafe { let _ = EnumWindows(Some(check), LPARAM(&mut target as *mut Target as isize)); }
    target.1
}

fn focus(hwnd: HWND) {
    unsafe {
        let current = GetCurrentThreadId();
        let target = GetWindowThreadProcessId(hwnd, None);
        if target != 0 && target != current && AttachThreadInput(current, target, true).as_bool() {
            let _ = SetFocus(Some(hwnd));
            let _ = AttachThreadInput(current, target, false);
        }
    }
}


impl crate::app::ImageViewerApp {
    pub(crate) fn open_task_manager_tab(&mut self, ctx: &egui::Context) {
        self.argus_tab.prewarm(ctx);
        let retry = self.argus_tab.error.is_some();
        let was_open = self.argus_tab.open;
        if self.argus_tab.executable.is_none() {
            if !self.argus_tab.open {
                self.argus_tab.executable = self.app_state_db.get_preference(PREF)
                    .map(PathBuf::from).filter(|path| path.is_file());
            }
            if self.argus_tab.executable.is_none() {
                self.argus_tab.hide();
                self.argus_tab.executable = rfd::FileDialog::new()
                    .set_title(rust_i18n::t!("tabs.argus_pick"))
                    .add_filter("Argus portable EXE", &["exe"])
                    .pick_file();
            }
        }
        if self.argus_tab.executable.is_some() {
            self.argus_tab.open = true;
            self.argus_tab.selected = true;
            self.update_video_visibility();
            if (!was_open || retry) && self.argus_tab.process.is_none() && self.argus_tab.pending.is_none() {
                self.argus_tab.launch(ctx);
            }
        }
    }
}
