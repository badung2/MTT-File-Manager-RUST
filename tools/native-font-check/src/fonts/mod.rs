// Production native.rs and native/windows.rs are copied here at CI runtime.
mod native;

mod selection {
    pub(super) fn default_native_scale(_ctx: &egui::Context) -> Option<f32> {
        Some(1.0)
    }
}
