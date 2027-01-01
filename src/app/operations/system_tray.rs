use crate::app::state::ImageViewerApp;
use eframe::egui;

mod snapshot;

fn close_routes_to_tray(minimize_to_tray: bool, explicit_exit: bool) -> bool {
    minimize_to_tray && !explicit_exit
}

fn validate_resident_preference_store(db: &crate::infrastructure::app_state_db::AppStateDb) -> Result<(), String> {
    if !db.is_on_primary_path() {
        return Err("The primary settings database is unavailable; no resident or login task changes were applied.".into());
    }
    Ok(())
}

impl ImageViewerApp {
    /// Called by main only after the exact installed login argument is validated.
    pub fn set_resident_startup_hidden(&mut self, hidden: bool) {
        self.resident_hidden = hidden;
        self.resident_autostart_supported =
            crate::infrastructure::windows::resident_autostart::is_protected_install();
    }

    pub(crate) fn refresh_resident_setting(&mut self) {
        if self.resident_change_pending.is_none() {
            use crate::infrastructure::windows::app_instances::{always_resident, ALWAYS_RESIDENT_KEY};
            // Keep the current choice on a failed/absent read. The startup
            // loader has already applied the default for a new profile.
            if let Some(value) = self.app_state_db.get_preference(ALWAYS_RESIDENT_KEY) {
                self.minimize_to_tray = always_resident(Some(value.as_str()));
            }
        }
    }

    pub(crate) fn request_resident_setting(&mut self, enabled: bool, ctx: &egui::Context) {
        if self.resident_change_pending.is_some() || enabled == self.minimize_to_tray {
            return;
        }
        // A temporary/in-memory fallback must never change the real login task
        // while writing a setting that will disappear on restart.
        if let Err(error) = validate_resident_preference_store(&self.app_state_db) {
            log::warn!("[RESIDENT] {error}");
            self.notifications.error(rust_i18n::t!("settings.resident_change_failed").to_string());
            return;
        }
        let installed = self.resident_autostart_supported;
        let db = self.app_state_db.clone();
        let (sender, receiver) = std::sync::mpsc::channel();
        let repaint = ctx.clone();
        let worker = std::thread::Builder::new().name("mtt-resident-setting".into()).spawn(move || {
            use crate::infrastructure::windows::{app_instances::ALWAYS_RESIDENT_KEY, resident_autostart};
            let result = resident_autostart::with_preference_lock(|| {
                // Re-read the stored choice inside the same per-user lock
                // used by the installer and other running/detached instances.
                let previous = resident_autostart::installed_preference_enabled()?;
                if installed {
                    if let Err(error) = resident_autostart::set_enabled(enabled) {
                        // A helper error or timeout may have followed a partial
                        // task update. Reconcile to the stored value if possible.
                        return match resident_autostart::set_enabled(previous) {
                            Ok(()) => Err(format!("Startup setting: {error}; previous task restored")),
                            Err(rollback) => Err(format!("Startup setting: {error}; startup rollback: {rollback}")),
                        };
                    }
                }
                if let Err(error) = db.set_preference(ALWAYS_RESIDENT_KEY, if enabled { "true" } else { "false" }) {
                    if installed {
                        if let Err(rollback) = resident_autostart::set_enabled(previous) {
                            return Err(format!("Preference save: {error}; startup rollback: {rollback}"));
                        }
                    }
                    return Err(error.to_string());
                }
                Ok(enabled)
            });
            let _ = sender.send(result);
            repaint.request_repaint();
        });
        match worker {
            Ok(_) => self.resident_change_pending = Some(receiver),
            Err(error) => {
                log::warn!("[RESIDENT] Could not start setting worker: {error}");
                self.notifications.error(rust_i18n::t!("settings.resident_change_failed").to_string());
            }
        }
    }

    pub(crate) fn poll_resident_setting(&mut self, ctx: &egui::Context) {
        let Some(receiver) = self.resident_change_pending.as_ref() else { return; };
        let result = match receiver.try_recv() {
            Ok(result) => result,
            Err(std::sync::mpsc::TryRecvError::Empty) => {
                ctx.request_repaint_after(std::time::Duration::from_millis(50));
                return;
            }
            Err(std::sync::mpsc::TryRecvError::Disconnected) => Err("Setting worker stopped".to_string()),
        };
        self.resident_change_pending = None;
        match result {
            Ok(enabled) => self.minimize_to_tray = enabled,
            Err(error) => {
                self.refresh_resident_setting();
                log::warn!("[RESIDENT] Could not update the startup preference: {error}");
                self.notifications.error(rust_i18n::t!("settings.resident_change_failed").to_string());
            }
        }
        if std::mem::take(&mut self.resident_close_after_change) {
            self.request_window_close(ctx);
        }
    }

    fn wait_for_resident_change(&mut self, ctx: &egui::Context) -> bool {
        if self.resident_change_pending.is_none() { return false; }
        if !self.resident_close_after_change {
            self.notifications.info(rust_i18n::t!("settings.resident_change_pending").to_string());
        }
        self.resident_close_after_change = true;
        ctx.send_viewport_cmd(egui::ViewportCommand::CancelClose);
        ctx.request_repaint_after(std::time::Duration::from_millis(50));
        true
    }

    pub(crate) fn resident_retained_content_dirty(&self) -> bool {
        // Hidden notify events are deliberately deferred, and watcher reload
        // can be debounced. An equal UI hash alone cannot prove freshness
        // while either queue contains a known listing change.
        #[cfg(feature = "notify-watcher")]
        if !self.deferred_fs_events.is_empty() || !self.fs_event_receiver.is_empty()
            || self.watcher_overflow_reload_for.is_some()
            || self.watcher_overflow_reload_inactive_for.is_some()
        {
            return true;
        }
        self.pending_auto_reload.iter().any(Option::is_some)
            || self.directory_dirty_registry.is_dirty(std::path::Path::new(&self.navigation_state.current_path))
            || self.dual_panel_inactive_state.as_ref().filter(|_| self.dual_panel_enabled)
                .is_some_and(|panel| self.directory_dirty_registry.is_dirty(std::path::Path::new(&panel.path)))
    }

    pub(crate) fn reveal_resident_window_geometry(&mut self, ctx: &egui::Context) {
        if std::mem::take(&mut self.resident_hidden) {
            if let Some(hwnd) = self.native_hwnd {
                crate::infrastructure::windows::resident_autostart::release_initial_visibility(hwnd);
                eframe::egui_wgpu::winit::set_root_resident_hidden_paint_hold(false);
            }
            if self.layout.saved_is_maximized {
                ctx.send_viewport_cmd(egui::ViewportCommand::Maximized(true));
            }
        }
    }

    pub(crate) fn request_window_close(&mut self, ctx: &egui::Context) {
        if self.wait_for_resident_change(ctx) { return; }
        // The cached shared setting is refreshed on focus and on the settings
        // page. Never wait on the SQLite reader before hiding a closing window.
        if self.window_exit_committed || self.exit_after_file_operations {
            self.commit_or_defer_window_exit(ctx);
            return;
        }
        if close_routes_to_tray(self.minimize_to_tray, self.tray_exit_requested)
            && self.hide_to_system_tray(ctx)
        {
            return;
        }
        self.commit_or_defer_window_exit(ctx);
    }

    fn file_work_blocks_exit(&self) -> bool {
        self.file_operations_active_for_background()
            || self.cleanup_state.is_working()
            || self.file_operation_state.copy_runtime.jobs().iter().any(|(_, job)| job.outcome().is_none())
    }

    fn commit_or_defer_window_exit(&mut self, ctx: &egui::Context) {
        if self.window_exit_committed || self.wait_for_resident_change(ctx) {
            return;
        }
        if self.file_work_blocks_exit() {
            // Do not sever the file-operation workers or hide a prompt that
            // can require user input. Keep their normal progress/cancel UI.
            if !self.exit_after_file_operations {
                log::info!("[EXIT] Waiting for in-flight file operations before closing.");
                self.notifications.info(rust_i18n::t!("notifications.exit_waiting_for_file_operations").to_string());
                self.file_operation_state.copy_panel.restore();
                // Explicit Exit can arrive from an already hidden tray window.
                // A waiting conflict/cancellation must be accessible, not
                // trapped behind a hidden viewport or native Argus HWND.
                if let Some(hwnd) = self.native_hwnd {
                    use windows::Win32::UI::WindowsAndMessaging::{IsIconic, IsWindowVisible};
                    let hidden = unsafe { !IsWindowVisible(hwnd).as_bool() || IsIconic(hwnd).as_bool() };
                    if hidden {
                        crate::infrastructure::windows::opening_motion::finish(hwnd);
                        self.reveal_resident_window_geometry(ctx);
                        crate::infrastructure::windows::system_tray::show_window(hwnd);
                        ctx.send_viewport_cmd(egui::ViewportCommand::Visible(true));
                        ctx.send_viewport_cmd(egui::ViewportCommand::Minimized(false));
                    }
                }
                #[cfg(all(windows, feature = "argus-experiment"))]
                if self.argus_tab.selected {
                    self.argus_tab.hide();
                    if self.tab_manager.has_explorer_tabs() {
                        self.select_explorer_tab();
                        self.update_video_visibility();
                    }
                }
            }
            self.exit_after_file_operations = true;
            ctx.send_viewport_cmd(egui::ViewportCommand::CancelClose);
            ctx.request_repaint_after(std::time::Duration::from_millis(100));
            return;
        }
        self.exit_after_file_operations = false;
        self.window_exit_committed = true;
        crate::ui::app::lifecycle::begin_committed_exit(self);
        crate::infrastructure::windows::system_tray::session_exit::remember_individual_close();
        ctx.send_viewport_cmd(egui::ViewportCommand::Close);
    }

    /// Consume genuine native close requests before rendering or waiting on
    /// GPU work. Ordinary tray coordination stays in its existing logic stage.
    pub(crate) fn handle_pending_window_close(&mut self, ctx: &egui::Context) {
        if self.window_exit_committed {
            return;
        }
        if crate::infrastructure::windows::system_tray::take_explicit_exit() {
            self.tray_exit_requested = true;
            self.commit_or_defer_window_exit(ctx);
            return;
        }
        if self.exit_after_file_operations {
            self.commit_or_defer_window_exit(ctx);
            return;
        }
        if ctx.input(|input| input.viewport().close_requested()) {
            self.request_window_close(ctx);
        }
    }

    pub(crate) fn handle_tray_and_close_events(&mut self, ctx: &egui::Context) {
        use crate::infrastructure::windows::system_tray::{session_exit, TrayAction};
        if self.window_exit_committed || self.exit_after_file_operations {
            return;
        }
        session_exit::bind(self.app_state_db.clone(), ctx.clone());
        if crate::app::instance_sessions::poll_restore_failure() {
            if let Some(hwnd) = self.native_hwnd {
                crate::infrastructure::windows::system_tray::warn_restore_failure(hwnd);
            }
        }
        self.publish_tray_snapshot(false);
        match crate::infrastructure::windows::system_tray::take_action() {
            Some(TrayAction::ExitAll) => {
                self.sync_to_tab();
                let session = crate::tabs::TabManagerSession::from_tab_manager(&self.tab_manager);
                if !self
                    .native_hwnd
                    .is_some_and(|hwnd| session_exit::begin(hwnd, session))
                {
                    if let Some(hwnd) = self.native_hwnd {
                        crate::infrastructure::windows::system_tray::warn_exit_failure(hwnd);
                    }
                }
            }
            Some(TrayAction::CaptureSession {
                requester,
                process_id,
                token,
            }) => {
                self.sync_to_tab();
                let session = crate::tabs::TabManagerSession::from_tab_manager(&self.tab_manager);
                session_exit::reply(requester, process_id, token, session);
            }
            Some(TrayAction::ExitFailed) => {
                if let Some(hwnd) = self.native_hwnd {
                    crate::infrastructure::windows::system_tray::warn_exit_failure(hwnd);
                }
            }
            Some(crate::infrastructure::windows::system_tray::TrayAction::Open) => {
                self.reveal_resident_window_geometry(ctx);
                if let Some(hwnd) = self.native_hwnd {
                    crate::infrastructure::windows::system_tray::show_window(hwnd);
                }
                ctx.send_viewport_cmd(egui::ViewportCommand::Visible(true));
                ctx.send_viewport_cmd(egui::ViewportCommand::Minimized(false));
                if let Some(hwnd) = self.native_hwnd {
                    crate::ui::app::opening_motion::arm_after_open(self, hwnd, ctx);
                }
                ctx.request_repaint();
            }
            Some(crate::infrastructure::windows::system_tray::TrayAction::Exit) => {
                self.tray_exit_requested = true;
                self.commit_or_defer_window_exit(ctx);
            }
            Some(crate::infrastructure::windows::system_tray::TrayAction::Activate(target)) => {
                self.activate_tray_target(&target);
                self.reveal_resident_window_geometry(ctx);
                if let Some(hwnd) = self.native_hwnd {
                    crate::infrastructure::windows::opening_motion::finish(hwnd);
                    crate::infrastructure::windows::system_tray::show_window(hwnd);
                }
                ctx.send_viewport_cmd(egui::ViewportCommand::Visible(true));
                ctx.send_viewport_cmd(egui::ViewportCommand::Minimized(false));
                ctx.request_repaint();
            }
            None => {}
        }
    }

    fn hide_to_system_tray(&mut self, ctx: &egui::Context) -> bool {
        let Some(hwnd) = self.native_hwnd else {
            return false;
        };
        if !crate::infrastructure::windows::system_tray::coordinator::available(hwnd) {
            log::warn!("[TRAY] Tray coordination is unavailable; closing normally");
            return false;
        }

        // A tray close remains a live session. Hide the native main/Argus
        // surface before flushing preferences, without entering exit cleanup.
        ctx.send_viewport_cmd(egui::ViewportCommand::CancelClose);
        crate::ui::app::clear_file_typeahead_ime(ctx);
        self.resident_hidden = true;
        crate::infrastructure::windows::system_tray::hide_window(hwnd);
        #[cfg(all(windows, feature = "argus-experiment"))]
        self.argus_tab.hide();
        crate::ui::app::opening_motion::remember_hidden(self, hwnd, true);
        ctx.send_viewport_cmd(egui::ViewportCommand::Visible(false));
        self.sync_to_tab();
        self.save_preferences();
        if !self.force_save_preferences() {
            log::warn!("[TRAY] Session could not be flushed before hiding the window");
        }
        self.publish_tray_snapshot(true);
        crate::infrastructure::windows::system_tray::coordinator::tick(hwnd);
        true
    }
}

#[cfg(test)]
mod tests {
    use super::{close_routes_to_tray, validate_resident_preference_store};

    #[test]
    fn resident_setting_rejects_nonpersistent_fallback_before_any_task_change() {
        let db = crate::infrastructure::app_state_db::AppStateDb::new_in_memory().unwrap();
        assert!(!db.is_on_primary_path());
        assert!(validate_resident_preference_store(&db).is_err());
        assert!(db.get_preference("minimize_to_tray").is_none());
    }

    #[test]
    fn close_paths_hide_to_tray_unless_explicit_exit_was_requested() {
        assert!(!close_routes_to_tray(false, false));
        assert!(close_routes_to_tray(true, false));
        assert!(!close_routes_to_tray(true, true));
    }
}
