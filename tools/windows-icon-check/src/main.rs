#[path = "../../../src/windows_app_icon.rs"]
mod windows_app_icon;

use windows::{
    Win32::{
        Foundation::{LPARAM, WPARAM},
        UI::WindowsAndMessaging::{
            CreateWindowExW, DestroyWindow, HICON, ICON_BIG, ICON_SMALL, SendMessageW,
            WINDOW_EX_STYLE, WM_GETICON, WS_OVERLAPPEDWINDOW,
        },
    },
    core::w,
};

fn main() -> windows::core::Result<()> {
    unsafe {
        let hwnd = CreateWindowExW(
            WINDOW_EX_STYLE::default(),
            w!("STATIC"),
            w!("Native Explorer icon test"),
            WS_OVERLAPPEDWINDOW,
            0, 0, 160, 100,
            None, None, None, None,
        )?;
        // The fixture has no executable icon resource, so the success path must
        // have extracted the host Windows Explorer icon.
        let icons = windows_app_icon::ExplorerWindowIcons::install(hwnd)
            .expect("load local Explorer native window icons");
        let get = |kind| {
            HICON(SendMessageW(hwnd, WM_GETICON, Some(WPARAM(kind as usize)), Some(LPARAM(0))).0 as *mut _)
        };
        let big = get(ICON_BIG);
        let small = get(ICON_SMALL);
        assert!(!big.is_invalid() && !small.is_invalid() && big != small);
        DestroyWindow(hwnd)?;
        drop(icons);
        println!("Installed distinct small and large native Explorer icons on a real HWND.");
    }
    Ok(())
}
