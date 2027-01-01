use crate::app::ImageViewerApp;
use crate::infrastructure::windows::opening_motion;
use windows::Win32::Foundation::HWND;

/// A full-window transition must not split the root and its independently
/// rendered task-manager/preview/properties surface. Existing child paths win.
pub(crate) fn root_eligible(app: &ImageViewerApp) -> bool {
    #[cfg(all(windows, feature = "argus-experiment"))]
    if app.argus_tab.selected || crate::infrastructure::windows::app_instances::has_pending_task_manager() {
        return false;
    }
    app.active_gpu_backend.eq_ignore_ascii_case("dx12")
        && !app.navigation_state.show_settings_window
        && app.properties_windows.is_empty()
        && !app.layout.saved_is_fullscreen
        && !app.window_effects.effect.active()
}

pub(crate) fn start_if_allowed(app: &ImageViewerApp, hwnd: HWND) -> bool {
    root_eligible(app) && opening_motion::start(hwnd)
}

/// Rapid entry into a separate native surface during the 250 ms effect should
/// restore full scale and opacity before that surface becomes visible. No normal-frame
/// enumeration or compositor calls once the short opening effect has ended.
pub(crate) fn finish_before_independent_surface(app: &ImageViewerApp) {
    if let Some(hwnd) = app.native_hwnd.filter(|hwnd| opening_motion::active(*hwnd)) {
        if !root_eligible(app) || opening_motion::independent_surface_visible(hwnd) {
            opening_motion::finish(hwnd);
        }
    }
}

/// Persist no new settings: just remember the exact eligible native root while
/// this live session is hidden. The next launch checks current OS preference.
pub(crate) fn remember_hidden(app: &ImageViewerApp, hwnd: HWND, warm: bool) {
    opening_motion::remember_hidden(hwnd,
        root_eligible(app) && !opening_motion::independent_surface_visible(hwnd),
        app.layout.saved_is_maximized, warm);
    // Cold startup, auxiliary windows, unsupported root configurations and
    // pressure always keep the original C250 fallback.
    if warm && eframe::egui_wgpu::winit::resident_hidden_probe_opt_in() && hidden_probe_eligible(app) {
        crate::app::state::cancel_pending_working_set_trim_for_native_restore();
        eframe::egui_wgpu::winit::set_resident_hidden_probe(Some(opening_motion::on_hidden_probe_present));
        log::info!("[OPENING] resident hidden probe enabled period_ms=1000");
    }
}

/// Intentionally narrow first experiment: an ordinary single Explorer list
/// without interactive overlays. Never execute arbitrary UI while hidden.
pub(crate) fn hidden_probe_eligible(app: &ImageViewerApp) -> bool {
    use windows::Win32::System::SystemInformation::{GlobalMemoryStatusEx,MEMORYSTATUSEX};
    let native_hidden=app.native_hwnd.is_some_and(|hwnd|
        !unsafe { windows::Win32::UI::WindowsAndMessaging::IsWindowVisible(hwnd) }.as_bool()
        && !unsafe { windows::Win32::UI::WindowsAndMessaging::IsIconic(hwnd) }.as_bool()
        && crate::infrastructure::windows::resident_autostart::initial_visibility_held(hwnd)
        && !opening_motion::independent_surface_visible(hwnd));
    if !(app.resident_hidden && native_hidden && root_eligible(app)
        && matches!(app.view_mode,crate::domain::file_entry::ViewMode::List)
        && !app.dual_panel_enabled && !app.show_preview_panel && app.media_preview.is_none()
        && !app.window_exit_committed && !app.exit_after_file_operations
        && !app.file_operations_active_for_background() && !app.cleanup_state.is_active()
        && !app.global_search.active && !app.command_palette.active && !app.context_menu.is_open
        && !app.shell_menu_loading && !app.open_with_loading && app.pending_shell_open_confirmation.is_none()
        && !app.is_item_dragging && !app.external_drop_active && app.pending_drag_move_confirmation.is_none()
        && app.renaming_state.is_none() && app.batch_rename_state.is_none() && app.sidebar_renaming.is_none()
        && app.sidebar_folder_rename.is_none() && !app.is_address_editing && !app.show_address_history_menu
        && app.folder_export.is_none() && app.folder_with_selection.is_none() && app.tab_dialog.is_none()
        && !app.show_save_group_dialog && !app.show_tag_manager && !app.network_location_wizard_pending()
        && !app.network_drive_dialog_pending() && app.pending_unlock_prompt.is_none()
    ) { return false; }
    let mut status=MEMORYSTATUSEX {dwLength:std::mem::size_of::<MEMORYSTATUSEX>() as u32,..Default::default()};
    unsafe { GlobalMemoryStatusEx(&mut status) }.is_ok()
        && status.ullAvailPhys>=2*1024*1024*1024 && status.ullAvailPageFile>=2*1024*1024*1024
        && status.dwMemoryLoad<90
}


/// Arm after ordinary tray-open logic, including its existing maximize request.
/// Other UI paths skip the effect if a native surface can become visible.
pub(crate) fn arm_after_open(app: &ImageViewerApp, hwnd: HWND, ctx: &eframe::egui::Context) {
    if !opening_motion::active(hwnd) { return; }
    if !root_eligible(app) || opening_motion::independent_surface_visible(hwnd) {
        opening_motion::finish(hwnd);
        return;
    }
    invalidate_known_dirty_content(app);
    if opening_motion::arm_resident(hwnd) {
        // One existing egui repaint deadline is only a fail-open, not a fade
        // loop. The exact native completion waiter posts the ready message.
        ctx.request_repaint_after(opening_motion::MAX_REVEAL_WAIT);
    }
}

/// A watcher message may arrive after the native restore was armed but before
/// the visible listing's background updates. Reject only the retained path.
pub(crate) fn invalidate_known_dirty_content(app: &ImageViewerApp) {
    if let Some(hwnd) = app.native_hwnd.filter(|hwnd| opening_motion::retained_content_pending(*hwnd)) {
        if app.resident_retained_content_dirty() {
            opening_motion::invalidate_dirty_retained_content(hwnd);
        }
    }
}
