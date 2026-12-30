#![cfg(all(windows, feature = "argus-experiment"))]

use eframe::egui;
use sha2::{Digest, Sha256};
use std::{
    fs::{self, File},
    io::{self, Read, Write},
    path::PathBuf,
    process::{Child, Command, Stdio},
    sync::mpsc::{self, Receiver, TryRecvError},
    time::{Duration, Instant},
};
use tempfile::TempDir;
use windows::{
    core::{w, BOOL},
    Win32::{
        Foundation::{HWND, LPARAM, WPARAM},
        System::Threading::{AttachThreadInput, GetCurrentThreadId},
        UI::{
            HiDpi::{AreDpiAwarenessContextsEqual, GetWindowDpiAwarenessContext},
            Input::KeyboardAndMouse::SetFocus,
            WindowsAndMessaging::*,
        },
    },
};

const X64_HASH: &str = "812d1f60254ccd0c14a24a18b55605aa0f109dde2b6a08b99feb15e0d8238a54";
const ARM64_HASH: &str = "b8ade7ec7317ece340038a92fa12fac32d272f2c6bbb7e1ed6c2bc832b884712";
const ID: &str = "dev.argus.taskmanager.mtt";
const PREF: &str = "argus_portable_executable";

struct OwnedArgus {
    child: Child,
    _directory: TempDir,
}

impl OwnedArgus {
    fn launch(path: PathBuf) -> io::Result<Self> {
        let directory = tempfile::Builder::new().prefix("mtt-argus-").tempdir()?;
        let executable = directory.path().join("argus.exe");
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
        if format!("{:x}", sha.finalize()) != expected {
            return Err(io::Error::other("Argus v0.10.1 official portable SHA-256 mismatch"));
        }

        let roaming = directory.path().join("roaming");
        let local = directory.path().join("local");
        let profile = roaming.join(ID);
        fs::create_dir_all(&profile)?;
        fs::create_dir_all(&local)?;
        fs::write(
            profile.join("settings.json"),
            r#"{"onboarding":999,"seenVersion":"0.10.1","closeToTray":false}"#,
        )?;
        // --identifier controls the single-instance lock as well as the data dir.
        let suffix = directory.path().file_name().unwrap().to_string_lossy();
        let identifier = format!("{ID}.{}", suffix.replace('-', ""));
        fs::rename(&profile, roaming.join(&identifier))?;
        let child = Command::new(executable)
            .args(["--identifier", &identifier, "--opaque-window"])
            .current_dir(directory.path())
            .env("APPDATA", roaming)
            .env("LOCALAPPDATA", local)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()?;
        // MTT can use process::exit or forced teardown, so do not rely on Drop alone.
        crate::viewer_processes::assign_to_job(&child);
        Ok(Self { child, _directory: directory })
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
    pub executable: Option<PathBuf>,
    pending: Option<Receiver<io::Result<OwnedArgus>>>,
    process: Option<OwnedArgus>,
    deadline: Option<Instant>,
    panel: Option<HWND>,
    child: Option<HWND>,
    position: Option<(i32, i32, i32, i32)>,
    visible: bool,
    error: Option<String>,
}

impl ArgusTab {
    pub fn launch(&mut self, ctx: &egui::Context) {
        let Some(path) = self.executable.clone() else { return };
        self.error = None;
        self.deadline = Some(Instant::now() + Duration::from_secs(15));
        let (tx, rx) = mpsc::channel();
        self.pending = Some(rx);
        let ctx = ctx.clone();
        if let Err(error) = std::thread::Builder::new()
            .name("mtt-argus-start".into())
            .spawn(move || {
                let _ = tx.send(OwnedArgus::launch(path));
                ctx.request_repaint();
            })
        {
            self.fail(error.to_string());
        }
    }

    fn fail(&mut self, error: impl Into<String>) {
        log::warn!("[Argus] {}", error.into());
        self.error = Some(rust_i18n::t!("tabs.argus_error").to_string());
        self.executable = None;
        self.stop(false);
    }

    pub fn show(
        &mut self,
        ui: &mut egui::Ui,
        parent: Option<HWND>,
        blocked: bool,
        db: &crate::infrastructure::app_state_db::AppStateDb,
    ) {
        let area = ui.available_rect_before_wrap();
        if let Some(rx) = &self.pending {
            match rx.try_recv() {
                Ok(Ok(process)) => { self.process = Some(process); self.pending = None; }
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
                    } else if let Some(path) = self.executable.as_deref().and_then(std::path::Path::to_str) {
                        let _ = db.try_set_preference(PREF, path);
                    }
                }
            }
        }
        if self.child.is_none() && self.error.is_none() && self.deadline.is_some_and(|end| end <= Instant::now()) {
            self.fail("No Argus window appeared in 15 seconds");
        }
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
            if self.error.is_none() {
                ui.ctx().request_repaint_after(Duration::from_millis(50));
            }
        } else {
            ui.ctx().request_repaint_after(Duration::from_millis(750));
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

    pub fn shutdown_now(&mut self) {
        self.stop(true);
    }

    pub fn close(&mut self) {
        self.open = false;
        self.selected = false;
        self.stop(false);
    }

    fn stop(&mut self, wait: bool) {
        self.hide();
        self.pending = None;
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
        if owner(hwnd) == target.0 && unsafe { IsWindowVisible(hwnd) }.as_bool()
            && unsafe { GetWindow(hwnd, GW_OWNER) }.is_err()
        {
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
        let start = !self.argus_tab.open || self.argus_tab.executable.is_none();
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
            if start {
                self.argus_tab.launch(ctx);
            }
        }
    }
}
