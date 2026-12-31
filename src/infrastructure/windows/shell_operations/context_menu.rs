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

#[derive(Clone, Copy)]
pub(crate) struct FavoriteMenuCommand<'a> {
    pub command: i32,
    pub label: &'a str,
    pub remove: bool,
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

fn favorite_verb(verb: &str) -> Option<bool> {
    if verb.eq_ignore_ascii_case("pintohome") {
        Some(false)
    } else if verb.eq_ignore_ascii_case("unpinfromhome") {
        Some(true)
    } else {
        None
    }
}

unsafe fn shell_favorite_verb(menu: &IContextMenu, id: u32, canonical: Option<&str>) -> Option<bool> {
    if let Some(verb) = canonical {
        return favorite_verb(verb);
    }
    // Match the existing defensive command-string bound. Some handlers only
    // expose the canonical verb in Unicode.
    if !(FIRST_COMMAND..=5000).contains(&id) {
        return None;
    }
    let mut buffer = [0u16; 256];
    menu.GetCommandString(
        (id - FIRST_COMMAND) as usize,
        GCS_VERBW,
        None,
        PSTR(buffer.as_mut_ptr().cast()),
        buffer.len() as u32,
    )
    .ok()?;
    let end = buffer.iter().position(|&unit| unit == 0)?;
    favorite_verb(&String::from_utf16(&buffer[..end]).ok()?)
}

unsafe fn menu_label(popup: HMENU, position: u32) -> Option<String> {
    let mut info = MENUITEMINFOW {
        cbSize: std::mem::size_of::<MENUITEMINFOW>() as u32,
        fMask: MIIM_STRING,
        ..Default::default()
    };
    GetMenuItemInfoW(popup, position, true, &mut info).ok()?;
    if info.cch > 4096 {
        return None;
    }
    let mut wide = vec![0u16; info.cch as usize + 1];
    info.dwTypeData = PWSTR(wide.as_mut_ptr());
    info.cch += 1;
    GetMenuItemInfoW(popup, position, true, &mut info).ok()?;
    String::from_utf16(wide.get(..info.cch as usize)?).ok()
}

fn favorite_label_with_mnemonic(label: &str, original: &str) -> String {
    let mut chars = original.chars();
    while let Some(ch) = chars.next() {
        if ch == '&' {
            match chars.next() {
                Some(key) if key.is_ascii_alphanumeric() => {
                    return format!("{label}(&{})", key.to_ascii_uppercase());
                }
                Some(_) => {}
                None => break,
            }
        }
    }
    label.to_owned()
}

unsafe fn install_favorite_menu_command(
    popup: HMENU,
    favorite: FavoriteMenuCommand<'_>,
    verb_for_id: impl Fn(u32) -> Option<bool>,
) -> Result<bool> {
    // The Shell owns these items: only replace leaf commands positively
    // identified by their language-independent Quick Access verb.
    let mut matches = Vec::new();
    for position in 0..GetMenuItemCount(Some(popup)).max(0) as u32 {
        let mut info = MENUITEMINFOW {
            cbSize: std::mem::size_of::<MENUITEMINFOW>() as u32,
            fMask: MIIM_ID | MIIM_FTYPE | MIIM_SUBMENU | MIIM_STATE,
            ..Default::default()
        };
        if GetMenuItemInfoW(popup, position, true, &mut info).is_err()
            || (info.fType & MFT_SEPARATOR) != MENU_ITEM_TYPE(0)
            || !info.hSubMenu.0.is_null()
            || !(FIRST_COMMAND..=LAST_COMMAND).contains(&info.wID)
        {
            continue;
        }
        if let Some(remove) = verb_for_id(info.wID) {
            let replaceable = (info.fType & MFT_OWNERDRAW) == MENU_ITEM_TYPE(0);
            matches.push((position, remove, info.fState, replaceable));
        }
    }

    if let Some(&(position, remove, state, _)) = matches.iter().find(|entry| entry.3) {
        let mut info = MENUITEMINFOW {
            cbSize: std::mem::size_of::<MENUITEMINFOW>() as u32,
            fMask: MIIM_ID | MIIM_STATE,
            wID: APP_COMMAND,
            fState: MENU_ITEM_STATE(state.0 & !MFS_DISABLED.0),
            ..Default::default()
        };
        // Keep the original OS label, mnemonic and bitmap when the direction
        // agrees. Otherwise use BD Explorer's own favorite state and label.
        let mut replacement = if remove != favorite.remove {
            let original = menu_label(popup, position).unwrap_or_default();
            let label = favorite_label_with_mnemonic(favorite.label, &original);
            label.encode_utf16().chain(Some(0)).collect::<Vec<_>>()
        } else {
            Vec::new()
        };
        if !replacement.is_empty() {
            info.fMask |= MIIM_STRING;
            info.dwTypeData = PWSTR(replacement.as_mut_ptr());
            info.cch = (replacement.len() - 1) as u32;
        }
        if SetMenuItemInfoW(popup, position, true, &info).is_ok() {
            // Remove only additional, positively identified favorite rows;
            // reverse order preserves the positions of all other commands.
            for &(duplicate, _, _, _) in matches.iter().rev() {
                if duplicate != position {
                    RemoveMenu(popup, duplicate, MF_BYPOSITION)?;
                }
            }
            return Ok(true);
        }
    }

    // No reliable native row (or replacement failed). Keep the original
    // menu usable and expose the existing, explicitly named app action.
    let label: Vec<u16> = format!("{} (BD Explorer)", favorite.label)
        .encode_utf16()
        .chain(Some(0))
        .collect();
    Ok(AppendMenuW(
        popup,
        MF_STRING,
        APP_COMMAND as usize,
        PCWSTR(label.as_ptr()),
    )
    .is_ok())
}

/// Display the Shell's real classic menu on the owning window's STA.
/// Errors returned before showing the menu are safe to fall back from.
pub(crate) fn show_shell_context_menu(
    hwnd: HWND,
    target: PopupTarget<'_>,
    screen: POINT,
    allow_rename: bool,
    favorite: Option<FavoriteMenuCommand<'_>>,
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
        let query = menu.QueryContextMenu(popup.0, 0, FIRST_COMMAND, LAST_COMMAND, flags);
        query.ok()?;
        if GetMenuItemCount(Some(popup.0)) <= 0 {
            return Err(Error::new(E_FAIL, "Shell produced no context menu items"));
        }

        let supplemental_id = if let Some(favorite) = favorite {
            // QueryContextMenu returns the number of reserved command offsets
            // in the HRESULT code; do not query IDs outside that allocation.
            let limit = FIRST_COMMAND + (query.0 as u32 & 0xffff);
            install_favorite_menu_command(popup.0, favorite, |id| {
                if id >= limit {
                    return None;
                }
                let canonical = native_menu::get_command_string(&menu, id);
                shell_favorite_verb(&menu, id, canonical.as_deref())
            })?
            .then_some(favorite.command)
        } else {
            None
        };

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

        // A Shell handler might restore a canonical row while opening its
        // menu, or in-place replacement might not have succeeded. Never
        // invoke that OS favorite action on an eligible BD Explorer folder.
        let canonical = native_menu::get_command_string(&menu, chosen);
        if let Some(favorite) = favorite {
            if shell_favorite_verb(&menu, chosen, canonical.as_deref()).is_some() {
                return Ok(PopupOutcome::SupplementalCommand(favorite.command));
            }
        }

        if let Some(verb) = canonical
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

    unsafe fn fixture_menu(rows: &[(u32, &str)]) -> PopupMenu {
        let popup = PopupMenu(CreatePopupMenu().unwrap());
        for &(id, text) in rows {
            let wide: Vec<u16> = text.encode_utf16().chain(Some(0)).collect();
            AppendMenuW(popup.0, MF_STRING, id as usize, PCWSTR(wide.as_ptr())).unwrap();
        }
        popup
    }

    #[test]
    fn quick_access_replaces_the_canonical_row_in_place_and_keeps_other_commands() {
        unsafe {
            let popup = fixture_menu(&[
                (11, "Open"),
                (12, "즐겨찾기에 고정(&Q)"),
                (13, "Open with app"),
                (14, "즐겨찾기에 고정(&Q)"),
                (15, "Unpin from Quick access"),
            ]);
            let favorite = FavoriteMenuCommand { command: -60, label: "즐겨찾기 추가", remove: false };
            assert!(install_favorite_menu_command(popup.0, favorite, |id| {
                favorite_verb(match id {
                    12 => "PinToHome",
                    15 => "unpinfromhome",
                    14 => "thirdparty.pin",
                    _ => "open",
                })
            }).unwrap());
            assert_eq!(GetMenuItemCount(Some(popup.0)), 4);
            assert_eq!(GetMenuItemID(popup.0, 0), 11);
            assert_eq!(GetMenuItemID(popup.0, 1), APP_COMMAND);
            assert_eq!(menu_label(popup.0, 1).as_deref(), Some("즐겨찾기에 고정(&Q)"));
            assert_eq!(GetMenuItemID(popup.0, 2), 13);
            assert_eq!(GetMenuItemID(popup.0, 3), 14);
            assert_eq!(menu_label(popup.0, 3).as_deref(), Some("즐겨찾기에 고정(&Q)"));
        }
    }

    #[test]
    fn quick_access_uses_bd_state_with_native_mnemonic_not_windows_state() {
        unsafe {
            let popup = fixture_menu(&[(21, "Pin to &Quick access"), (22, "7-Zip")]);
            let favorite = FavoriteMenuCommand { command: -61, label: "즐겨찾기에서 제거", remove: true };
            assert!(install_favorite_menu_command(popup.0, favorite, |id| {
                (id == 21).then_some(false)
            }).unwrap());
            assert_eq!(GetMenuItemCount(Some(popup.0)), 2);
            assert_eq!(GetMenuItemID(popup.0, 0), APP_COMMAND);
            assert_eq!(menu_label(popup.0, 0).as_deref(), Some("즐겨찾기에서 제거(&Q)"));
            assert_eq!(GetMenuItemID(popup.0, 1), 22);

            let popup = fixture_menu(&[(31, "Unpin from &Quick access")]);
            let favorite = FavoriteMenuCommand { command: -60, label: "즐겨찾기 추가", remove: false };
            assert!(install_favorite_menu_command(popup.0, favorite, |id| {
                (id == 31).then_some(true)
            }).unwrap());
            assert_eq!(GetMenuItemID(popup.0, 0), APP_COMMAND);
            assert_eq!(menu_label(popup.0, 0).as_deref(), Some("즐겨찾기 추가(&Q)"));
        }
    }

    #[test]
    fn quick_access_falls_back_without_guessing_a_similar_label() {
        unsafe {
            let popup = fixture_menu(&[(41, "Pin to &Quick access"), (42, "Pin to Start")]);
            let favorite = FavoriteMenuCommand { command: -60, label: "즐겨찾기 추가", remove: false };
            assert!(install_favorite_menu_command(popup.0, favorite, |id| {
                favorite_verb(if id == 41 { "example.pin" } else { "pintostart" })
            }).unwrap());
            assert_eq!(GetMenuItemCount(Some(popup.0)), 3);
            assert_eq!(GetMenuItemID(popup.0, 0), 41);
            assert_eq!(GetMenuItemID(popup.0, 1), 42);
            assert_eq!(GetMenuItemID(popup.0, 2), APP_COMMAND);
            assert_eq!(menu_label(popup.0, 2).as_deref(), Some("즐겨찾기 추가 (BD Explorer)"));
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
