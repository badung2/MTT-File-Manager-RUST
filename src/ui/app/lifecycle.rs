use crate::app::ImageViewerApp;
use crate::infrastructure::onedrive;
use eframe::egui;

pub(crate) const STARTUP_REVEAL_TICK: usize = 2;
const OPENGL_TEXTURE_FLUSH_ENV: &str = "MTT_OPENGL_FLUSH_TEXTURES";

fn environment_flag_enabled(name: &str) -> bool {
    std::env::var(name)
        .map(|value| {
            matches!(
                value.trim().to_ascii_lowercase().as_str(),
                "1" | "true" | "yes" | "on"
            )
        })
        .unwrap_or(false)
}

fn should_preserve_opengl_texture_handles(app: &ImageViewerApp) -> bool {
    app.is_opengl_backend() && !environment_flag_enabled(OPENGL_TEXTURE_FLUSH_ENV)
}

fn should_flush_gpu_textures_after_focus_restore(
    idle_secs: f64,
    preserve_opengl_texture_handles: bool,
) -> bool {
    idle_secs >= 60.0 && !preserve_opengl_texture_handles
}

fn recover_empty_current_folder_after_restore(app: &mut ImageViewerApp, reason: &str) {
    if crate::domain::special_paths::is_virtual_path(&app.navigation_state.current_path) {
        return;
    }
    if !app.search_query.is_empty() || app.is_loading_folder || app.items_rebuild_in_flight {
        return;
    }
    if !app.all_items.is_empty() {
        return;
    }

    log::warn!(
        "[LIFECYCLE] Empty current listing detected after restore ({reason}) - reloading: {}",
        app.navigation_state.current_path
    );
    app.loaded_path.clear();
    app.load_folder(false);
    app.ui_ctx.request_repaint();
}

pub fn handle_startup_sequence(
    app: &mut ImageViewerApp,
    ctx: &egui::Context,
    startup_fonts_ready: bool,
) {
    if app.startup_tick < STARTUP_REVEAL_TICK {
        if should_hold_startup_reveal(app.startup_tick, startup_fonts_ready) {
            ctx.request_repaint();
            return;
        }
        app.startup_tick += 1;

        if app.startup_tick == 1 {
            log::info!(
                "[STARTUP-TIMELINE] tick 1 (cloak + geometry) t_ms={}",
                crate::app::startup_timeline::elapsed_ms()
            );
            // Frame 1: Apply saved theme before anything else
            crate::ui::theme::apply_theme_visuals(ctx, app.theme_mode);

            // Frame 1: Apply saved geometry while window is hidden. Maximizing
            // a hidden window shows it, so cloak it first.
            if let Some(hwnd) = app.native_hwnd.filter(|_| !app.resident_hidden) {
                app.startup_cloak = crate::ui::app::startup_cloak::StartupCloak::begin(
                    hwnd,
                    app.layout.saved_is_maximized,
                );
            }
            if app.layout.saved_is_maximized && !app.resident_hidden {
                ctx.send_viewport_cmd(egui::ViewportCommand::Maximized(true));
            } else {
                ctx.send_viewport_cmd(egui::ViewportCommand::InnerSize(egui::Vec2::new(
                    app.layout.saved_window_width,
                    app.layout.saved_window_height,
                )));
            }
        }

        if app.startup_tick == STARTUP_REVEAL_TICK {
            // A trusted login launch is tray-only, without stealing focus.
            // Eframe's first-paint auto-show is not evidence of user intent.
            // The exact HWND's initial-visibility hold is released only by
            // a real restore. A missing hold or unavailable tray fails open.
            use crate::infrastructure::windows::{resident_autostart, system_tray};
            let keep_hidden = should_keep_resident_startup_hidden(app.resident_hidden, || {
                app.native_hwnd.is_some_and(|hwnd| resident_autostart::initial_visibility_held(hwnd)
                    && system_tray::coordinator::available(hwnd))
            });
            if keep_hidden {
                if let Some(hwnd) = app.native_hwnd {
                    crate::infrastructure::windows::system_tray::hide_window(hwnd);
                    super::opening_motion::remember_hidden(app, hwnd);
                }
                ctx.send_viewport_cmd(egui::ViewportCommand::Visible(false));
            } else {
                app.reveal_resident_window_geometry(ctx);
                ctx.send_viewport_cmd(egui::ViewportCommand::Visible(true));
                ctx.send_viewport_cmd(egui::ViewportCommand::Focus);
            }

            // Remove pinned folders that were deleted while the app was closed
            app.cleanup_deleted_pinned_folders();

            // The active filesystem folder is already loading. Virtual views
            // still need their setup before restoring a transferred browser.
            if app.navigation_state.is_computer_view {
                app.setup_computer_view();
            } else if app.navigation_state.is_recycle_bin_view {
                app.setup_recycle_bin_view();
            } else if let Some(tag_id) = crate::domain::special_paths::tag_id_from_view_path(
                &app.navigation_state.current_path,
            ) {
                app.setup_tag_view(tag_id);
            } else if crate::domain::special_paths::is_search_view_path(
                &app.navigation_state.current_path,
            ) {
                app.load_folder(false);
            }

            // Legacy sessions still need their inactive folder. Restored
            // panel tabs may have started it in dual_panel_enable_for_restore;
            // keep loaded_path so the folder guard can reuse that work.
            if app.dual_panel_enabled {
                app.with_inactive_panel(|app| {
                    if app.navigation_state.is_computer_view {
                        app.setup_computer_view();
                    } else if app.navigation_state.is_recycle_bin_view {
                        app.setup_recycle_bin_view();
                    } else if let Some(tag_id) =
                        crate::domain::special_paths::tag_id_from_view_path(
                            &app.navigation_state.current_path,
                        )
                    {
                        app.setup_tag_view(tag_id);
                    } else {
                        app.load_folder_for_inactive();
                    }
                });
            }

            // Special-view setup resets search/scroll state. Restore the moved
            // browser only after both panels have gone through that setup.
            crate::app::tab_transfer::restore_browser_state(app);
            app.sync_to_tab();
            app.run_post_startup_jobs(ctx);
            if !crate::app::tab_transfer::confirm_startup(app)
                || !crate::app::instance_sessions::confirm_startup(app)
            {
                app.tray_exit_requested = true;
                ctx.send_viewport_cmd(egui::ViewportCommand::Close);
            }
            if app.resident_hidden {
                log::info!("[STARTUP-TIMELINE] tick 2 (resident hidden) t_ms={}", crate::app::startup_timeline::elapsed_ms());
            } else {
                log::info!("[STARTUP-TIMELINE] tick 2 (Visible sent) t_ms={}", crate::app::startup_timeline::elapsed_ms());
            }
        }

        // Keep the loop running fast during startup
        ctx.request_repaint();
    }
}

fn should_keep_resident_startup_hidden(requested: bool, held_and_tray_available: impl FnOnce() -> bool) -> bool {
    requested && held_and_tray_available()
}

fn should_hold_startup_reveal(startup_tick: usize, startup_fonts_ready: bool) -> bool {
    startup_tick + 1 == STARTUP_REVEAL_TICK && !startup_fonts_ready
}

pub fn track_window_state(app: &mut ImageViewerApp, ctx: &egui::Context) {
    use crate::infrastructure::windows::window_subclass::{
        freeze_layout, is_in_size_move, layout_phase, take_size_move_started, try_unfreeze_layout,
        WindowLayoutPhase,
    };

    let (
        size_changed,
        maximized_changed,
        fullscreen_changed,
        is_minimized,
        minimized_changed,
        valid_inner_size,
    ) = ctx.input(|i| {
        let mut size_changed = false;
        let mut maximized_changed = false;

        // Detect if window is minimized
        let viewport = i.viewport();
        let minimized = viewport.minimized.unwrap_or(false);
        let prev_minimized = app.layout.saved_is_minimized;
        let minimized_changed = minimized != prev_minimized;
        let is_maximized = viewport.maximized.unwrap_or(false);
        let valid_inner_size = viewport.inner_rect.and_then(|rect| {
            let width = rect.width();
            let height = rect.height();
            (width.is_finite() && height.is_finite() && width > 100.0 && height > 100.0)
                .then(|| rect.size())
        });

        if let Some(size) = valid_inner_size {
            // Only save size when the window is visible, valid, and not maximized.
            if !app.resident_hidden && !minimized && !is_maximized {
                if (app.layout.saved_window_width - size.x).abs() > 1.0
                    || (app.layout.saved_window_height - size.y).abs() > 1.0
                {
                    size_changed = true;
                }
                app.layout.saved_window_width = size.x;
                app.layout.saved_window_height = size.y;
            }
        }

        if !app.resident_hidden {
            if is_maximized != app.layout.saved_is_maximized {
                maximized_changed = true;
            }
            app.layout.saved_is_maximized = is_maximized;
        }

        let new_fullscreen = viewport.fullscreen.unwrap_or(false);
        let fullscreen_changed = new_fullscreen != app.layout.saved_is_fullscreen;
        app.layout.saved_is_fullscreen = new_fullscreen;

        (
            size_changed,
            maximized_changed,
            fullscreen_changed,
            minimized,
            minimized_changed,
            valid_inner_size,
        )
    });

    if !is_minimized {
        if let Some(size) = valid_inner_size {
            try_unfreeze_layout(size.x, size.y);
        }
    }

    // Detect background→foreground transitions (window regains focus after being unfocused)
    // This catches the case where the app was NOT minimized but simply behind other windows,
    // which still causes OS paging and GPU wake spikes on return.
    let is_focused = ctx.input(|i| i.viewport().focused.unwrap_or(true));
    let mut restored_from_background = false;
    if is_focused && !app.was_focused {
        app.refresh_resident_setting();
        app.resume_periodic_drive_refresh();
        let idle_secs = app
            .focus_lost_at
            .map(|t| t.elapsed().as_secs_f64())
            .unwrap_or(0.0);
        app.focus_lost_at = None;
        if idle_secs > 5.0 {
            app.minimized_duration_secs = idle_secs;
            app.last_restore_time = std::time::Instant::now();
            // Hard-reset peak to the current average so adaptive throttling
            // doesn't starve upload budgets on the very first frames.
            app.frame_time_peak_ms = app.frame_time_avg_ms.max(16.0);
            // The OpenGL-specific policy keeps Glow texture handles warm across
            // ordinary focus loss. A time-only flush discards the already-warm
            // grid and forces texture reconstruction after fullscreen video or
            // another GPU app.
            let preserve_opengl_texture_handles = should_preserve_opengl_texture_handles(app);
            let texture_flush = should_flush_gpu_textures_after_focus_restore(
                idle_secs,
                preserve_opengl_texture_handles,
            );
            if texture_flush {
                flush_gpu_textures_for_reupload(app, "focus-restore");
            }
            // Burst window: short and proportional.  The purpose is only to
            // let the upload pipeline run at full speed while the first few
            // frames are still slow from OS paging — not to keep burning
            // CPU/GPU on continuous repaints for many seconds after.
            let burst_secs = (2.0 + (idle_secs / 120.0)).min(5.0);
            app.restore_burst_until =
                Some(std::time::Instant::now() + std::time::Duration::from_secs_f64(burst_secs));
            log::info!(
                "[LIFECYCLE] App regained focus after {:.1}s in background - burst {:.1}s, texture_flush={}, retained_glow_textures={}",
                idle_secs,
                burst_secs,
                texture_flush,
                idle_secs >= 60.0 && preserve_opengl_texture_handles,
            );
        }

        restored_from_background = true;
        app.request_current_folder_liveness_probe("window focus restored");
        app.reload_folder_size_policy();
    }
    if !is_focused && app.was_focused {
        app.focus_lost_at = Some(std::time::Instant::now());
    }
    app.was_focused = is_focused;

    let size_move_started = take_size_move_started();
    if !is_focused || is_minimized || is_in_size_move() || size_move_started {
        app.dismiss_context_menu();
    }

    // Hiding to the tray (SW_HIDE) never minimizes the window, so background
    // memory maintenance follows either state instead of only minimization.
    let backgrounded =
        is_minimized || crate::infrastructure::windows::window_subclass::is_backgrounded();
    if backgrounded != app.was_backgrounded {
        app.was_backgrounded = backgrounded;
        if backgrounded {
            if !app.resident_hidden || !app.native_hwnd.is_some_and(crate::infrastructure::windows::opening_motion::resident_precompose::has_target) {
                app.begin_background_memory_trim();
            }
        } else {
            app.cancel_background_memory_trim();
        }
    }

    // Handle minimization state changes - CRITICAL for OneDrive thread management
    if minimized_changed {
        app.layout.saved_is_minimized = is_minimized;
        onedrive::set_app_minimized(is_minimized);

        if is_minimized {
            log::info!("[LIFECYCLE] App minimized - canceling OneDrive operations");
            // Track when we were minimized to calculate inactivity duration on restore
            app.last_restore_time = std::time::Instant::now();
        } else {
            // Calculate how long the app was minimized
            let minimized_secs = app.last_restore_time.elapsed().as_secs_f64();
            app.minimized_duration_secs = minimized_secs;
            app.last_restore_time = std::time::Instant::now();
            app.frame_time_peak_ms = app.frame_time_avg_ms.max(16.0);
            // Same rule as the focus-restore path: while OpenGL restore
            // preservation is active, Glow texture handles survive a minimize
            // cycle, so flushing them only forces a full re-decode + re-upload storm.
            let preserve_opengl_texture_handles = should_preserve_opengl_texture_handles(app);
            let texture_flush = should_flush_gpu_textures_after_focus_restore(
                minimized_secs,
                preserve_opengl_texture_handles,
            );
            if texture_flush {
                flush_gpu_textures_for_reupload(app, "minimize-restore");
            }
            if minimized_secs > 5.0 {
                let burst_secs = (2.0 + minimized_secs / 120.0).min(5.0);
                app.restore_burst_until = Some(
                    std::time::Instant::now() + std::time::Duration::from_secs_f64(burst_secs),
                );
            }
            app.run_deferred_post_load_visual_work();
            log::info!(
                "[LIFECYCLE] App restored after {:.1}s of inactivity - burst, texture_flush={}",
                minimized_secs,
                texture_flush
            );

            restored_from_background = true;
            app.request_current_folder_liveness_probe("window restored from minimized");
        }
    }

    if restored_from_background {
        recover_empty_current_folder_after_restore(app, "background->foreground transition");
    }

    // LAYOUT FREEZE: Capture sidebar widths before minimize
    // This happens when egui reports minimized but we haven't frozen yet
    if is_minimized && (minimized_changed || layout_phase() == WindowLayoutPhase::Normal) {
        // Freeze layout with current sidebar widths
        freeze_layout(
            app.layout.sidebar_left_width,
            app.layout.sidebar_right_width,
        );
    }

    // Save preferences when window state changes
    if size_changed || maximized_changed {
        app.save_preferences();
    }

    if maximized_changed || fullscreen_changed {
        if let Some(hwnd) = app.native_hwnd {
            let no_round = app.layout.saved_is_maximized || app.layout.saved_is_fullscreen;
            crate::infrastructure::windows::window_corners::apply_window_corner_preference(
                hwnd, no_round,
            );
        }
    }
}

/// Flush GPU texture cache so visible items are re-uploaded from the RGBA RAM
/// cache on the next frame. Callers use this for minimize recovery or backends
/// that require a full texture rebuild after a prolonged focus loss.
///
/// Only the VRAM layer is cleared — the RGBA RAM cache (Layer 2) is kept intact,
/// so re-uploads are fast (no disk I/O).  Icons and folder previews are also
/// flushed since they suffer from the same paging effect.
fn flush_gpu_textures_for_reupload(app: &mut ImageViewerApp, reason: &str) {
    if app.uses_opengl_specific_performance_policy() {
        flush_opengl_gpu_textures_for_reupload(app, reason);
        return;
    }

    let textures = app.cache_manager.texture_cache.len();
    let folder_previews = app.cache_manager.folder_preview_cache.len();
    let icons = app.cache_manager.icon_cache.len();

    app.discard_thumbnail_pipeline_for_navigation(reason, true);
    app.cache_manager.texture_cache.clear();
    app.cache_manager.folder_preview_cache.clear();
    app.cache_manager.folder_preview_loading.clear();
    app.cache_manager.icon_cache.clear();
    app.cache_manager.loading_set.clear();
    app.cache_manager.pending_upload_set.clear();

    // Clear pending queue — stale generation data would be rejected anyway,
    // and new requests from the grid renderer will flow in immediately.
    app.pending_thumbnails.clear();

    log::info!(
        "[LIFECYCLE] Flushed thumbnail pipeline after prolonged inactivity reason={}: {} thumbnails, {} folder previews, {} icons",
        reason, textures, folder_previews, icons
    );
}

fn flush_opengl_gpu_textures_for_reupload(app: &mut ImageViewerApp, reason: &str) {
    let queued_removed = app.thumbnail_queue.clear_pending();
    let textures = app.cache_manager.texture_cache.len();
    let folder_previews = app.cache_manager.folder_preview_cache.len();
    let icons = app.cache_manager.icon_cache.len();

    while app.image_receiver.try_recv().is_ok() {}
    while let Ok(preview_data) = app.folder_preview_receiver.try_recv() {
        app.cache_manager
            .finish_folder_preview_loading(&preview_data.path);
    }

    app.cache_manager.texture_cache.clear();
    app.cache_manager.folder_preview_cache.clear();
    app.cache_manager.icon_cache.clear();
    app.cache_manager.loading_set.clear();
    app.cache_manager.folder_preview_requests.invalidate_all();
    app.cache_manager.clear_folder_preview_inflight_state();
    app.cache_manager.pending_upload_set.clear();
    app.pending_thumbnails.clear();
    app.suppress_next_folder_preview_invalidation.clear();
    app.thumbnail_request_epochs.clear();

    let visible_keep = app.current_dynamic_texture_keep_count();
    if app.cache_manager.texture_cache.cap().get() < visible_keep {
        app.cache_manager
            .retune_texture_cache_capacity(visible_keep);
    }
    if app.cache_manager.rgba_data_cache.cap().get() < visible_keep {
        app.cache_manager.retune_rgba_cache_capacity(visible_keep);
    }
    let folder_preview_keep = app.current_dynamic_folder_preview_keep_count();
    if app.cache_manager.folder_preview_cache.cap().get() < folder_preview_keep {
        app.cache_manager
            .retune_folder_preview_cache_capacity(folder_preview_keep);
    }

    app.last_texture_cache_retune = std::time::Instant::now()
        .checked_sub(std::time::Duration::from_secs(10))
        .unwrap_or_else(std::time::Instant::now);
    app.ui_ctx.request_repaint();

    log::info!(
        "[LIFECYCLE] OpenGL restore flushed GPU textures without trimming RGBA reason={}: {} thumbnails, {} folder previews, {} icons, queued={}",
        reason,
        textures,
        folder_previews,
        icons,
        queued_removed,
    );
}

/// Hide the actual native window immediately, before ownership cleanup,
/// preference persistence, logger flush or worker waits. Restrict popup
/// enumeration to this process and its separately owned Argus PID.
pub(crate) fn hide_closing_windows(app: &mut ImageViewerApp) {
    #[cfg(windows)]
    {
        use windows::Win32::UI::WindowsAndMessaging::{ShowWindow, SW_HIDE};
        if let Some(hwnd) = app.native_hwnd {
            unsafe { let _ = ShowWindow(hwnd, SW_HIDE); }
            crate::infrastructure::windows::opening_motion::finish(hwnd);
        }
        hide_process_windows(std::process::id());
        #[cfg(feature = "argus-experiment")]
        app.argus_tab.hide_for_exit();
    }
}

#[cfg(windows)]
pub(crate) fn hide_process_windows(pid: u32) {
    use windows::{
        core::BOOL,
        Win32::{
            Foundation::{HWND, LPARAM},
            UI::WindowsAndMessaging::{EnumWindows, GetWindowThreadProcessId, IsWindowVisible, ShowWindowAsync, SW_HIDE},
        },
    };
    unsafe extern "system" fn hide(hwnd: HWND, param: LPARAM) -> BOOL {
        unsafe {
            let mut owner = 0;
            GetWindowThreadProcessId(hwnd, Some(&mut owner));
            if owner == param.0 as u32 && IsWindowVisible(hwnd).as_bool() {
                let _ = ShowWindowAsync(hwnd, SW_HIDE);
            }
        }
        true.into()
    }
    unsafe { let _ = EnumWindows(Some(hide), LPARAM(pid as isize)); }
}

fn arm_exit_watchdog(delay: std::time::Duration) {
    // Do not log from this thread: the logger itself may own the stuck lock.
    let _ = std::thread::Builder::new()
        .name("exit-watchdog".into())
        .spawn(move || {
            std::thread::sleep(delay);
            crate::infrastructure::windows::terminate_current_process(0);
        });
}

pub(crate) fn begin_committed_exit(app: &mut ImageViewerApp) {
    // This outer deadline starts when the actual exit is committed, not
    // while a file job runs. It also covers a stuck event-loop close,
    // property/session save or shutdown FFI before the shorter watchdog.
    arm_exit_watchdog(std::time::Duration::from_secs(30));
    hide_closing_windows(app);
}

pub fn handle_exit(app: &mut ImageViewerApp) {
    if !app.window_exit_committed {
        // System-driven exits can bypass the ordinary custom titlebar route.
        begin_committed_exit(app);
    }
    #[cfg(all(windows, feature = "argus-experiment"))]
    app.argus_tab.shutdown_now();
    if let Some(size) = app.properties_windows.close_all() {
        app.layout.properties_window_size = Some(crate::app::properties::clamp_size(size));
    }
    let exit_order =
        crate::infrastructure::windows::system_tray::session_exit::individual_close_order();
    if let Some(hwnd) = app.native_hwnd {
        crate::infrastructure::windows::system_tray::coordinator::shutdown(hwnd);
    }
    // Prevent the incremental GC from starting another app-state DB write.
    crate::app::init_workers::stop_gc_worker();

    // Capture and persist live panel/tab state before any teardown can block.
    app.sync_to_tab();
    if app.force_save_preferences() {
        log::info!("[EXIT] Preferences saved.");
    } else {
        log::error!("[EXIT] Preferences could not be saved.");
    }

    if !crate::app::instance_sessions::save_individual(app, exit_order) {
        log::error!(
            "[EXIT] Restart session could not be saved; retaining the previous valid session"
        );
    }

    // Retain the tighter normal cleanup deadline after final persistence.
    arm_exit_watchdog(std::time::Duration::from_secs(5));

    // ── Phase 1: cooperative shutdown ────────────────────────────────────
    // Persist queued cover removals while the DB and cover worker are available.
    app.flush_pending_folder_cover_removals_for_shutdown();
    app.tag_persistence.flush_for_shutdown();

    // Signal all background workers to exit by dropping their Senders.
    // Each worker loop breaks on RecvError and runs its destructors.
    app.shutdown_background_workers();
    log::info!("[EXIT] Background worker channels disconnected.");

    // Shut down libmpv to release GPU/decoder resources.
    if let Some(preview) = app.media_preview.as_mut() {
        preview.shutdown();
    }
    app.media_preview = None;

    // Kill standalone video player process if running
    app.kill_video_player_process();
    crate::viewer_processes::terminate_all();

    // Cancel worker I/O and wait for the enumerator before process exit.
    let io_cancel_handle = std::thread::Builder::new()
        .name("io-cancel".into())
        .spawn(|| {
            let cancelled =
                crate::infrastructure::windows::cancel_pending_io_on_current_process_threads();
            if cancelled > 0 {
                log::info!(
                    "[EXIT] Cancelled synchronous I/O on {} thread(s)",
                    cancelled
                );
            }
        })
        .ok();
    if let Some(handle) = io_cancel_handle {
        let _ = handle.join();
    }

    // ── Phase 2: minimal grace for channel-drop propagation ───────────
    // Workers break on RecvError within microseconds.  A short yield is
    // sufficient; anything still alive is stuck in a kernel call and
    // process::exit will tear it down.
    std::thread::sleep(std::time::Duration::from_millis(30));
    log::info!("[EXIT] Grace period elapsed. Exiting.");
    crate::infrastructure::diagnostic_logger::flush();

    // ── Phase 3: exit process ────────────────────────────────────────────
    // std::process::exit runs libc atexit handlers (including SQLite's) and
    // is sufficient for clean teardown when workers have already stopped.
    std::process::exit(0);
}

#[cfg(test)]
mod tests {
    use super::{should_flush_gpu_textures_after_focus_restore, should_hold_startup_reveal, should_keep_resident_startup_hidden};

    #[test]
    fn resident_startup_stays_hidden_only_while_exact_hold_and_tray_are_available() {
        assert!(should_keep_resident_startup_hidden(true, || true));
        assert!(!should_keep_resident_startup_hidden(true, || false));
        assert!(!should_keep_resident_startup_hidden(false, || panic!("ordinary startup must not query the resident hold or tray")));
    }

    #[test]
    fn startup_waits_for_fonts_only_before_the_reveal_tick() {
        assert!(!should_hold_startup_reveal(0, false));
        assert!(should_hold_startup_reveal(1, false));
        assert!(!should_hold_startup_reveal(1, true));
        assert!(!should_hold_startup_reveal(2, false));
    }

    #[test]
    fn prolonged_glow_focus_restore_keeps_warm_texture_handles() {
        assert!(!should_flush_gpu_textures_after_focus_restore(59.9, true));
        assert!(!should_flush_gpu_textures_after_focus_restore(
            90.0 * 60.0,
            true
        ));
    }

    #[test]
    fn prolonged_non_glow_focus_restore_keeps_existing_flush_policy() {
        assert!(!should_flush_gpu_textures_after_focus_restore(59.9, false));
        assert!(should_flush_gpu_textures_after_focus_restore(60.0, false));
    }
}
