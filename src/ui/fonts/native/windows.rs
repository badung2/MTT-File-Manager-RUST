//! App context/monitor lifecycle, keeping the shared atlas in sync.
use eframe::egui;
use egui::epaint::text::invalidate_native_glyph_atlases;
use raw_window_handle::{HasWindowHandle as _, RawWindowHandle};
use std::time::{Duration,Instant};
use super::raster::{initialize,refresh_profile,update_theme};

struct ProfileWatcher {
    hwnd:usize,
    checked:Instant,
}
impl egui::plugin::Plugin for ProfileWatcher {
    fn debug_name(&self)->&'static str { "mtt_native_text_profile" }
    fn input_hook(&mut self,ctx:&egui::Context,_:&mut egui::RawInput) {
        // Called before epaint starts the pass, preventing stale monitor
        // geometry or the opposite theme from contaminating the new atlas.
        let theme_changed=update_theme(ctx.global_style().visuals.dark_mode);
        let profile_changed=if self.checked.elapsed()>=Duration::from_millis(250) {
            self.checked=Instant::now();refresh_profile(self.hwnd)
        } else {false};
        if theme_changed||profile_changed {
            invalidate_native_glyph_atlases();
            ctx.request_repaint();
        }
    }
}
pub(super) fn configure(cc:&eframe::CreationContext<'_>) {
    let hwnd=cc.window_handle().ok().and_then(|handle|match handle.as_raw() {
        RawWindowHandle::Win32(window)=>Some(window.hwnd.get() as usize),_=>None,
    }).unwrap_or(0);
    let allow_rgb=cc.wgpu_render_state.as_ref()
        .is_some_and(|state|state.renderer.read().supports_rgb_font_atlas());
    initialize(hwnd,allow_rgb,cc.egui_ctx.global_style().visuals.dark_mode);
    cc.egui_ctx.add_plugin(ProfileWatcher{hwnd,checked:Instant::now()});
    log::info!("[NATIVE-TEXT] configured glyph renderer rgb_supported={allow_rgb}");
}
