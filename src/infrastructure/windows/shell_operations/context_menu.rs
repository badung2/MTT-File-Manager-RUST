use std::os::windows::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use windows::core::*;
use windows::Win32::Foundation::*;
use windows::Win32::System::Registry::HKEY;
use windows::Win32::System::Threading::GetCurrentThreadId;
use windows::Win32::UI::Input::KeyboardAndMouse::{GetKeyState, VK_CONTROL, VK_SHIFT};
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;

/// Opens a file with its default application.
///
/// Mirrors how Explorer invokes an item: `ShellExecuteExW` with
/// `SEE_MASK_INVOKEIDLIST` and the owning window. This gives the launched
/// process the same shell context Explorer provides, including the OS
/// app-mode/dark theme used by the target application.
pub fn open_with_shell(path: &Path, hwnd: Option<HWND>) -> Result<()> {
    unsafe {
        let path_wide: Vec<u16> = path.as_os_str().encode_wide().chain(Some(0)).collect();
        // Supply a per-launch CWD, never change the file manager's process CWD.
        let working_directory = super::working_directory::for_shell_open(path);
        let working_directory_wide: Option<Vec<u16>> =
            working_directory.map(|dir| dir.as_os_str().encode_wide().chain(Some(0)).collect());

        let mut exec_info = SHELLEXECUTEINFOW {
            cbSize: std::mem::size_of::<SHELLEXECUTEINFOW>() as u32,
            fMask: SEE_MASK_INVOKEIDLIST,
            hwnd: hwnd.unwrap_or_default(),
            lpVerb: PCWSTR::null(),
            lpFile: PCWSTR(path_wide.as_ptr()),
            lpParameters: PCWSTR::null(),
            lpDirectory: working_directory_wide
                .as_ref()
                .map_or(PCWSTR::null(), |wide| PCWSTR(wide.as_ptr())),
            nShow: SW_SHOWNORMAL.0,
            hInstApp: HINSTANCE(std::ptr::null_mut()),
            lpIDList: std::ptr::null_mut(),
            lpClass: PCWSTR::null(),
            hkeyClass: HKEY::default(),
            dwHotKey: 0,
            Anonymous: Default::default(),
            hProcess: HANDLE(std::ptr::null_mut()),
        };

        if ShellExecuteExW(&mut exec_info).is_err() {
            return Err(Error::new(
                E_FAIL,
                format!("ShellExecuteExW failed for path {:?}", path),
            ));
        }

        Ok(())
    }
}

/// Opens the Windows "Open with" dialog for the given file path.
/// Uses ShellExecuteExW with the "openas" verb and SEE_MASK_INVOKEIDLIST
/// so the dialog is shown as a child of the given parent window.
pub fn open_with_dialog(path: &Path, hwnd: HWND) -> Result<()> {
    unsafe {
        let path_str = path.to_string_lossy().to_string();
        let path_wide: Vec<u16> = path_str.encode_utf16().chain(std::iter::once(0)).collect();
        let verb: Vec<u16> = "openas".encode_utf16().chain(std::iter::once(0)).collect();

        let mut exec_info = SHELLEXECUTEINFOW {
            cbSize: std::mem::size_of::<SHELLEXECUTEINFOW>() as u32,
            fMask: SEE_MASK_INVOKEIDLIST,
            hwnd,
            lpVerb: PCWSTR(verb.as_ptr()),
            lpFile: PCWSTR(path_wide.as_ptr()),
            lpParameters: PCWSTR::null(),
            lpDirectory: PCWSTR::null(),
            nShow: SW_SHOWNORMAL.0,
            hInstApp: HINSTANCE(std::ptr::null_mut()),
            lpIDList: std::ptr::null_mut(),
            lpClass: PCWSTR::null(),
            hkeyClass: HKEY::default(),
            dwHotKey: 0,
            Anonymous: Default::default(),
            hProcess: HANDLE(std::ptr::null_mut()),
        };

        let success = ShellExecuteExW(&mut exec_info);
        if success.is_err() {
            return Err(Error::new(
                E_FAIL,
                format!("ShellExecuteExW 'openas' failed for path {:?}", path),
            ));
        }

        Ok(())
    }
}

const FIRST_COMMAND: u32 = 1;
const LAST_COMMAND: u32 = 0x7FFF;
const APP_COMMAND: u32 = LAST_COMMAND + 1;
const MENU_SUBCLASS_ID: usize = 2;

/// Commands that require MTT's own selection, clipboard, or folder view.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum AppMenuVerb {
    Open,
    Cut,
    Copy,
    Paste,
    Rename,
    Refresh,
}

impl AppMenuVerb {
    fn from_canonical_verb(verb: &str) -> Option<Self> {
        match verb.to_ascii_lowercase().as_str() {
            "open" => Some(Self::Open),
            "cut" => Some(Self::Cut),
            "copy" => Some(Self::Copy),
            "paste" => Some(Self::Paste),
            "rename" => Some(Self::Rename),
            "refresh" => Some(Self::Refresh),
            _ => None,
        }
    }
}

#[derive(Clone, Copy)]
pub(crate) enum PopupTarget<'a> {
    Items(&'a [PathBuf]),
    Background(&'a Path),
}

pub(crate) enum PopupOutcome {
    Dismissed,
    Invoked,
    /// Command selected but execution failed. Never retry through the fallback menu.
    CommandFailed(Error),
    AppCommand(AppMenuVerb),
    SupplementalCommand(i32),
}

struct PopupMenu(HMENU);

impl Drop for PopupMenu {
    fn drop(&mut self) {
        unsafe {
            let _ = DestroyMenu(self.0);
        }
    }
}

enum MenuMessages {
    V3(IContextMenu3),
    V2(IContextMenu2),
}

struct MenuSubclass<'a> {
    hwnd: HWND,
    // Keep the borrowed message receiver alive until the subclass is removed.
    _messages: &'a MenuMessages,
}

impl<'a> MenuSubclass<'a> {
    fn install(hwnd: HWND, messages: &'a MenuMessages) -> Result<Self> {
        let installed = unsafe {
            SetWindowSubclass(
                hwnd,
                Some(forward_menu_message),
                MENU_SUBCLASS_ID,
                std::ptr::from_ref(messages) as usize,
            )
        };
        if !installed.as_bool() {
            return Err(Error::new(E_FAIL, "Cannot subclass the Shell menu owner"));
        }
        Ok(Self {
            hwnd,
            _messages: messages,
        })
    }
}

impl Drop for MenuSubclass<'_> {
    fn drop(&mut self) {
        unsafe {
            let _ = RemoveWindowSubclass(self.hwnd, Some(forward_menu_message), MENU_SUBCLASS_ID);
        }
    }
}

extern "system" fn forward_menu_message(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    id: usize,
    data: usize,
) -> LRESULT {
    unsafe {
        if message == WM_NCDESTROY {
            let _ = RemoveWindowSubclass(hwnd, Some(forward_menu_message), id);
        } else if message == WM_INITMENUPOPUP
            || message == WM_MENUCHAR
            || ((message == WM_DRAWITEM || message == WM_MEASUREITEM) && wparam.0 == 0)
        {
            // The owner thread enters the modal menu loop with the receiver still alive.
            let receiver = &*(data as *const MenuMessages);
            match receiver {
                MenuMessages::V3(menu) => {
                    let mut result = LRESULT(0);
                    if menu
                        .HandleMenuMsg2(message, wparam, lparam, Some(&mut result))
                        .is_ok()
                    {
                        return if message == WM_DRAWITEM || message == WM_MEASUREITEM {
                            LRESULT(1)
                        } else {
                            result
                        };
                    }
                }
                MenuMessages::V2(menu) if message != WM_MENUCHAR => {
                    if menu.HandleMenuMsg(message, wparam, lparam).is_ok() {
                        return LRESULT(if message == WM_INITMENUPOPUP { 0 } else { 1 });
                    }
                }
                MenuMessages::V2(_) => {}
            }
        }
        DefSubclassProc(hwnd, message, wparam, lparam)
    }
}

fn bind_context_menu(hwnd: HWND, target: PopupTarget<'_>) -> Result<IContextMenu> {
    match target {
        PopupTarget::Items(paths) => super::super::native_menu::selection_context_menu(hwnd, paths),
        PopupTarget::Background(path) => {
            super::super::shell_new::background_context_menu(hwnd, path)
        }
    }
}

/// Display the Shell's real classic menu on the owning window's STA.
/// Errors returned before showing the menu are safe to fall back from.
pub(crate) fn show_shell_context_menu(
    hwnd: HWND,
    target: PopupTarget<'_>,
    screen: POINT,
    allow_rename: bool,
    supplemental: Option<(i32, &str)>,
    handle_app_verb: impl Fn(AppMenuVerb) -> bool,
) -> Result<PopupOutcome> {
    use super::super::{native_menu, shell_transfer::OleScope};

    if hwnd.0.is_null() || unsafe { GetWindowThreadProcessId(hwnd, None) != GetCurrentThreadId() } {
        return Err(Error::new(
            E_INVALIDARG,
            "Shell menu needs its owner's UI thread",
        ));
    }
    let _ole = OleScope::initialize()?;
    let menu = bind_context_menu(hwnd, target)?;
    let working_directory = match target {
        PopupTarget::Items(paths) => paths.first().and_then(|path| path.parent()),
        PopupTarget::Background(path) => Some(path),
    };

    unsafe {
        let popup = PopupMenu(CreatePopupMenu()?);
        let shift = GetKeyState(VK_SHIFT.0 as i32) < 0;
        let mut flags = CMF_NORMAL;
        if shift {
            flags |= CMF_EXTENDEDVERBS;
        }
        if allow_rename {
            flags |= CMF_CANRENAME;
        }
        menu.QueryContextMenu(popup.0, 0, FIRST_COMMAND, LAST_COMMAND, flags)
            .ok()?;
        if GetMenuItemCount(Some(popup.0)) <= 0 {
            return Err(Error::new(E_FAIL, "Shell produced no context menu items"));
        }

        // Never forward an app-owned command as an offset into the Shell menu.
        // If appending fails, the original native menu remains usable.
        let supplemental_id = supplemental.and_then(|(id, label)| {
            let wide: Vec<u16> = label.encode_utf16().chain(Some(0)).collect();
            AppendMenuW(
                popup.0,
                MF_STRING,
                APP_COMMAND as usize,
                PCWSTR(wide.as_ptr()),
            )
            .ok()
            .map(|()| id)
        });

        let receiver = menu
            .cast::<IContextMenu3>()
            .map(MenuMessages::V3)
            .or_else(|_| menu.cast::<IContextMenu2>().map(MenuMessages::V2))
            .ok();
        let subclass = receiver
            .as_ref()
            .map(|receiver| MenuSubclass::install(hwnd, receiver))
            .transpose()?;
        let chosen = TrackPopupMenuEx(
            popup.0,
            (TPM_RETURNCMD | TPM_RIGHTBUTTON).0,
            screen.x,
            screen.y,
            hwnd,
            None,
        )
        .0 as u32;
        drop(subclass);
        let _ = PostMessageW(Some(hwnd), WM_NULL, WPARAM(0), LPARAM(0));

        if !IsWindow(Some(hwnd)).as_bool() {
            return Ok(PopupOutcome::Dismissed);
        }
        if chosen == APP_COMMAND {
            return Ok(supplemental_id.map_or(
                PopupOutcome::Dismissed,
                PopupOutcome::SupplementalCommand,
            ));
        }
        if !(FIRST_COMMAND..=LAST_COMMAND).contains(&chosen) {
            return Ok(PopupOutcome::Dismissed);
        }

        if let Some(verb) = native_menu::get_command_string(&menu, chosen)
            .and_then(|verb| AppMenuVerb::from_canonical_verb(&verb))
            .filter(|verb| handle_app_verb(*verb))
        {
            return Ok(PopupOutcome::AppCommand(verb));
        }

        let mut modifiers = 0;
        if GetKeyState(VK_SHIFT.0 as i32) < 0 {
            modifiers |= CMIC_MASK_SHIFT_DOWN;
        }
        if GetKeyState(VK_CONTROL.0 as i32) < 0 {
            modifiers |= CMIC_MASK_CONTROL_DOWN;
        }
        Ok(match native_menu::invoke_menu_command_with_modifiers(
            hwnd, &menu, chosen, screen, working_directory, modifiers,
        ) {
            Ok(()) => PopupOutcome::Invoked,
            Err(error) => PopupOutcome::CommandFailed(error),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::infrastructure::windows::shell_transfer::OleScope;

    fn assert_shell_builds_menu(hwnd: HWND, target: PopupTarget<'_>) {
        let menu = bind_context_menu(hwnd, target).unwrap();
        unsafe {
            let popup = PopupMenu(CreatePopupMenu().unwrap());
            menu.QueryContextMenu(popup.0, 0, FIRST_COMMAND, LAST_COMMAND, CMF_NORMAL)
                .ok()
                .unwrap();
            assert!(GetMenuItemCount(Some(popup.0)) > 0);
        }
    }

    #[test]
    fn builds_real_windows_file_folder_multi_selection_and_background_menus() {
        let _ole = OleScope::initialize().unwrap();
        let temp = tempfile::tempdir().unwrap();
        let folder = temp.path().join("한글 Folder");
        std::fs::create_dir(&folder).unwrap();
        let file = temp.path().join("한글 File.txt");
        std::fs::write(&file, b"fixture").unwrap();
        let hwnd = unsafe { GetDesktopWindow() };
        assert_shell_builds_menu(hwnd, PopupTarget::Items(std::slice::from_ref(&file)));
        assert_shell_builds_menu(hwnd, PopupTarget::Items(std::slice::from_ref(&folder)));
        assert_shell_builds_menu(hwnd, PopupTarget::Items(&[file, folder]));
        assert_shell_builds_menu(hwnd, PopupTarget::Background(temp.path()));
    }

    #[test]
    fn rejects_cross_folder_selection_without_creating_a_partial_menu() {
        let _ole = OleScope::initialize().unwrap();
        let temp = tempfile::tempdir().unwrap();
        let folder = temp.path().join("other");
        std::fs::create_dir(&folder).unwrap();
        let paths = [temp.path().join("one.txt"), folder.join("two.txt")];
        for path in &paths {
            std::fs::write(path, b"fixture").unwrap();
        }
        let hwnd = unsafe { GetDesktopWindow() };
        let failure = bind_context_menu(hwnd, PopupTarget::Items(&paths)).unwrap_err();
        assert_eq!(failure.code(), E_INVALIDARG);
    }
}
