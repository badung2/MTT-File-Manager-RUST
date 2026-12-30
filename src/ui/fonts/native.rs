//! Rasterize ordinary, one-line UI text with Windows DirectWrite while leaving
//! egui's layout, accessibility, selection and edit paths intact.
use eframe::egui;

#[cfg(all(windows, target_env = "msvc"))]
mod windows;

pub(crate) fn with_background<R>(fill: egui::Color32, paint: impl FnOnce() -> R) -> R {
    #[cfg(all(windows, target_env = "msvc"))]
    {
        windows::with_background(fill, paint)
    }
    #[cfg(not(all(windows, target_env = "msvc")))]
    {
        let _ = fill;
        paint()
    }
}

pub(crate) fn static_label(
    ui: &mut egui::Ui,
    text: egui::RichText,
    use_available_width: bool,
) -> egui::Response {
    #[cfg(all(windows, target_env = "msvc"))]
    let position = windows::begin(ui, use_available_width.then(|| ui.available_width()));
    #[cfg(not(all(windows, target_env = "msvc")))]
    let _ = use_available_width;
    let response = ui.label(text);
    #[cfg(all(windows, target_env = "msvc"))]
    if !response.is_pointer_button_down_on() && !response.has_focus() {
        // A settings card is part of an independently composed modal.
        // Only the file list supplies a confirmed opaque backing for RGB.
        windows::finish(ui, position, false);
    }
    response
}

pub(crate) fn file_name(
    ui: &egui::Ui,
    position: egui::Pos2,
    text: String,
    font: egui::FontId,
    color: egui::Color32,
    available_width: f32,
    uniform_backing: bool,
) {
    #[cfg(all(windows, target_env = "msvc"))]
    let start = windows::begin(ui, Some(available_width));
    #[cfg(not(all(windows, target_env = "msvc")))]
    let _ = (available_width, uniform_backing);
    ui.painter()
        .text(position, egui::Align2::LEFT_TOP, text, font, color);
    #[cfg(all(windows, target_env = "msvc"))]
    windows::finish(ui, start, uniform_backing);
}
