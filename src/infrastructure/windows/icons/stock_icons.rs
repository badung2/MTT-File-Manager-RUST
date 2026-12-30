// Modified in the Korean Windows fork: native folder and application icons.
use crate::domain::file_entry::IconSize;
use windows::Win32::UI::Shell::{
    SHGetStockIconInfo, SHGSI_ICON, SHGSI_ICONLOCATION, SHGSI_LARGEICON, SHSTOCKICONID,
    SHSTOCKICONINFO, SIID_FOLDER, SIID_SERVERSHARE, SIID_SHIELD,
};
use windows::Win32::UI::WindowsAndMessaging::DestroyIcon;

/// Extract the native shared-network-folder icon from Windows' local resources.
pub fn extract_network_location_icon(
    size: IconSize,
) -> Result<(Vec<u8>, u32, u32), Box<dyn std::error::Error>> {
    extract_stock_icon(SIID_SERVERSHARE, size)
}

pub(crate) fn extract_stock_folder_icon(
    size: IconSize,
) -> Result<(Vec<u8>, u32, u32), Box<dyn std::error::Error>> {
    extract_stock_icon(SIID_FOLDER, size)
}

/// Use the first icon resource of Windows' Explorer without copying the asset.
pub fn extract_explorer_app_icon() -> Result<(Vec<u8>, u32, u32), Box<dyn std::error::Error>> {
    use windows::Win32::System::SystemInformation::GetWindowsDirectoryW;

    let mut directory = [0u16; 260];
    // SAFETY: the buffer is writable; its length is passed by the binding.
    let length = unsafe { GetWindowsDirectoryW(Some(&mut directory)) } as usize;
    if length == 0 || length >= directory.len() {
        return Err("Windows directory is unavailable".into());
    }
    let directory = String::from_utf16(&directory[..length])?;
    let path = std::path::Path::new(&directory).join("explorer.exe");
    let resource = format!("{},0", path.display());
    super::file_icons::extract_icon_resource(&resource, IconSize::Jumbo)
        .or_else(|_| super::file_icons::extract_icon_resource(&resource, IconSize::Large))
}

fn extract_stock_icon(
    id: SHSTOCKICONID,
    size: IconSize,
) -> Result<(Vec<u8>, u32, u32), Box<dyn std::error::Error>> {
    let mut info = SHSTOCKICONINFO {
        cbSize: std::mem::size_of::<SHSTOCKICONINFO>() as u32,
        ..Default::default()
    };
    // Request only the resource location: this does not allocate an HICON or
    // query a network path. The resource extractor handles icon ownership.
    unsafe { SHGetStockIconInfo(id, SHGSI_ICONLOCATION, &mut info)? };
    let path_units = info.szPath;
    let end = path_units
        .iter()
        .position(|&unit| unit == 0)
        .unwrap_or(path_units.len());
    let path = String::from_utf16(&path_units[..end])?;
    if path.is_empty() {
        return Err("Windows stock icon resource is unavailable".into());
    }
    let index = info.iIcon;
    super::file_icons::extract_icon_resource(&format!("{path},{index}"), size)
}

/// Windows' shield, marking an action that asks for administrator rights.
/// The large size, so it stays sharp when drawn small on high-DPI screens.
pub fn extract_shield_icon() -> Result<(Vec<u8>, u32, u32), Box<dyn std::error::Error>> {
    let mut info = SHSTOCKICONINFO {
        cbSize: std::mem::size_of::<SHSTOCKICONINFO>() as u32,
        ..Default::default()
    };
    // SAFETY: `info` is sized for the call; the icon it returns is ours to destroy.
    unsafe {
        SHGetStockIconInfo(SIID_SHIELD, SHGSI_ICON | SHGSI_LARGEICON, &mut info)?;
        let pixels = crate::infrastructure::windows::bitmap_conversion::hicon_to_rgba(info.hIcon);
        let _ = DestroyIcon(info.hIcon);
        pixels
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn installed_shell_provides_application_and_folder_icons() {
        for (pixels, width, height) in [
            extract_explorer_app_icon().expect("the installed Windows Explorer icon"),
            extract_stock_folder_icon(IconSize::Large).expect("the Windows stock folder icon"),
        ] {
            assert!(width > 0 && height > 0);
            assert_eq!(pixels.len(), (width * height * 4) as usize);
            assert!(pixels.chunks_exact(4).any(|rgba| rgba[3] != 0));
        }
    }
}
