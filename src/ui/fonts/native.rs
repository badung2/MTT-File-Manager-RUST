//! Use DirectWrite at the common epaint glyph-rasterization boundary on Windows.
//! Shaping, placement, wrapping, selection, clipping and IME remain upstream.
#[cfg(all(windows, target_env = "msvc"))]
mod windows;
#[cfg(all(windows, target_env = "msvc"))]
mod raster;

pub(crate) fn configure(cc: &eframe::CreationContext<'_>) {
    #[cfg(all(windows, target_env = "msvc"))]
    windows::configure(cc);
    #[cfg(not(all(windows, target_env = "msvc")))]
    let _ = cc;
}
