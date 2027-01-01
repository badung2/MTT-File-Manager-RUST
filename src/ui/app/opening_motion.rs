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
pub(crate) fn remember_hidden(app: &ImageViewerApp, hwnd: HWND) {
    opening_motion::remember_hidden(hwnd,
        root_eligible(app) && !opening_motion::independent_surface_visible(hwnd),
        app.layout.saved_is_maximized);
}

/// Deliberately narrow opt-in diagnostic; never render interactive overlays
/// or reset a workspace in a visually hidden, native-visible root.
pub(crate) fn hidden_probe_eligible(app:&ImageViewerApp) -> bool {
    use crate::app::startup_location::{remembers_workspace,REMEMBER_WORKSPACE_KEY};
    use windows::Win32::System::SystemInformation::{GlobalMemoryStatusEx,MEMORYSTATUSEX};
    let path=app.navigation_state.current_path.as_bytes();
    let local=path.len()>=3&&path[0].is_ascii_alphabetic()&&path[1]==b':'&&(path[2]==b'\\'||path[2]==b'/');
    let fixed=local&&unsafe {windows::Win32::Storage::FileSystem::GetDriveTypeW(windows::core::PCWSTR([path[0] as u16,b':' as u16,b'\\' as u16,0].as_ptr()))}==3;
    let native_hidden=app.native_hwnd.is_some_and(|hwnd|
        opening_motion::resident_precompose::native_hidden_or_precomposed(hwnd)
        && !unsafe {windows::Win32::UI::WindowsAndMessaging::IsIconic(hwnd)}.as_bool()
        && crate::infrastructure::windows::resident_autostart::initial_visibility_held(hwnd)
        && !opening_motion::independent_surface_visible(hwnd)
        && opening_motion::resident_precompose::listing_unchanged(hwnd,(app.items_revision,app.generation)));
    if !(app.resident_hidden&&native_hidden&&root_eligible(app)&&fixed
        && remembers_workspace(app.app_state_db.get_preference(REMEMBER_WORKSPACE_KEY).as_deref())
        && matches!(app.view_mode,crate::domain::file_entry::ViewMode::List)
        && !app.resident_retained_content_dirty()
        && !app.dual_panel_enabled&&!app.show_preview_panel&&app.media_preview.is_none()
        && !app.window_exit_committed&&!app.exit_after_file_operations
        && !app.file_operations_active_for_background()&&!app.cleanup_state.is_open()&&!app.cleanup_state.is_active()
        && !app.file_operation_state.copy_runtime.jobs().iter().any(|(_,job)|job.outcome().is_none())
        && app.file_operation_state.compression_progress.try_lock().is_ok_and(|p|p.is_none())
        && app.file_operation_state.extraction_progress.try_lock().is_ok_and(|p|p.is_none())
        && !app.global_search.active&&!app.command_palette.active&&!app.context_menu.is_open
        && !app.shell_menu_loading&&!app.open_with_loading&&app.pending_shell_open_confirmation.is_none()
        && !app.is_item_dragging&&!app.external_drop_active&&app.pending_drag_move_confirmation.is_none()
        && app.renaming_state.is_none()&&app.batch_rename_state.is_none()&&app.sidebar_renaming.is_none()
        && app.sidebar_folder_rename.is_none()&&!app.is_address_editing&&!app.show_address_history_menu
        && app.folder_export.is_none()&&app.folder_with_selection.is_none()&&app.tab_dialog.is_none()
        && !app.show_save_group_dialog&&!app.show_tag_manager&&!app.network_location_wizard_pending()
        && !app.network_drive_dialog_pending()&&app.pending_unlock_prompt.is_none()
        && !crate::app::operations::tabs::transfer_pending(&app.ui_ctx)
        && !app.ui_ctx.memory(|memory|memory.top_modal_layer().is_some())) {return false;}
    let mut status=MEMORYSTATUSEX{dwLength:std::mem::size_of::<MEMORYSTATUSEX>() as u32,..Default::default()};
    unsafe {GlobalMemoryStatusEx(&mut status)}.is_ok()&&status.ullAvailPhys>=2*1024*1024*1024
        &&status.ullAvailPageFile>=2*1024*1024*1024&&status.dwMemoryLoad<90
}
pub(crate) fn schedule_owner_cloak(app:&ImageViewerApp,hwnd:HWND,ctx:&eframe::egui::Context) {
    if opening_motion::resident_precompose::enabled()&&opening_motion::system_animation_enabled()&&hidden_probe_eligible(app)
        &&opening_motion::resident_precompose::schedule(hwnd,(app.items_revision,app.generation)) {
        crate::app::state::cancel_pending_working_set_trim_for_native_restore();
        ctx.request_repaint_after(std::time::Duration::from_millis(550));
    }
}
pub(crate) fn tick_owner_cloak(app:&ImageViewerApp,ctx:&eframe::egui::Context) {
    if let Some(hwnd)=app.native_hwnd.filter(|hwnd|opening_motion::resident_precompose::has_target(*hwnd)) {
        opening_motion::resident_precompose::tick(hwnd,hidden_probe_eligible(app),ctx);
    }
}
pub(crate) fn invalidate_known_dirty_content(app:&ImageViewerApp) {
    if let Some(hwnd)=app.native_hwnd.filter(|hwnd|opening_motion::retained_content_pending(*hwnd)) {
        if app.resident_retained_content_dirty()||!opening_motion::retained_listing_matches(hwnd,(app.items_revision,app.generation))
            ||!root_eligible(app)||app.exit_after_file_operations
            ||app.file_operations_active_for_background()||app.cleanup_state.is_open() {
            opening_motion::invalidate_dirty_retained_content(hwnd);
        }
    }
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
