// SPDX-License-Identifier: Apache-2.0
//! Window and task-switcher icon loaded from the user's installed Explorer.
use std::os::windows::ffi::OsStrExt;
use std::path::PathBuf;
use windows::{
    Win32::{
        Foundation::{HWND, LPARAM, WPARAM},
        System::SystemInformation::GetWindowsDirectoryW,
        UI::{
            HiDpi::{GetDpiForWindow, GetSystemMetricsForDpi},
            Shell::SHDefExtractIconW,
            WindowsAndMessaging::{
                DestroyIcon, HICON, ICON_BIG, ICON_SMALL, SM_CXICON, SM_CXSMICON, SendMessageW,
                WM_SETICON,
            },
        },
    },
    core::PCWSTR,
};

/// Keep the two HICONs alive until eframe has shut down the main window.
pub struct ExplorerWindowIcons {
    small: HICON,
    big: HICON,
}

impl ExplorerWindowIcons {
    pub fn install(hwnd: HWND) -> Option<Self> {
        let mut directory = [0u16; 260];
        let len = unsafe { GetWindowsDirectoryW(Some(&mut directory)) } as usize;
        if len == 0 || len >= directory.len() {
            return None;
        }
        let path = PathBuf::from(String::from_utf16(&directory[..len]).ok()?).join("explorer.exe");
        let dpi = unsafe { GetDpiForWindow(hwnd) }.max(96);
        let big_size = unsafe { GetSystemMetricsForDpi(SM_CXICON, dpi) } as u32;
        let small_size = unsafe { GetSystemMetricsForDpi(SM_CXSMICON, dpi) } as u32;
        let size = big_size | (small_size << 16);
        let icons = Self::extract(path, size).or_else(|| {
            Self::extract(std::env::current_exe().ok()?, size)
        })?;

        // SAFETY: this is our live root window, and both HICONs outlive it.
        unsafe {
            SendMessageW(
                hwnd, WM_SETICON, Some(WPARAM(ICON_BIG as usize)), Some(LPARAM(icons.big.0 as isize)),
            );
            SendMessageW(
                hwnd, WM_SETICON, Some(WPARAM(ICON_SMALL as usize)), Some(LPARAM(icons.small.0 as isize)),
            );
        }
        Some(icons)
    }

    fn extract(path: PathBuf, size: u32) -> Option<Self> {
        let path: Vec<u16> = path.as_os_str().encode_wide().chain(Some(0)).collect();
        let mut icons = Self {
            small: HICON::default(),
            big: HICON::default(),
        };
        // SAFETY: path is nul terminated; output HICONs are owned by icons.
        unsafe {
            SHDefExtractIconW(
                PCWSTR(path.as_ptr()),
                0,
                0,
                Some(&mut icons.big),
                Some(&mut icons.small),
                size,
            )
            .ok()
            .ok()?;
        }
        (!icons.small.is_invalid() && !icons.big.is_invalid()).then_some(icons)
    }
}

impl Drop for ExplorerWindowIcons {
    fn drop(&mut self) {
        unsafe {
            if !self.small.is_invalid() {
                let _ = DestroyIcon(self.small);
            }
            if !self.big.is_invalid() && self.big != self.small {
                let _ = DestroyIcon(self.big);
            }
        }
    }
}
