use crate::app::state::ImageViewerApp;
use eframe::egui;

mod snapshot;

fn close_routes_to_tray(minimize_to_tray: bool, explicit_exit: bool) -> bool {
    minimize_to_tray && !explicit_exit
}

impl ImageViewerApp {
    pub(crate) fn request_window_close(&mut self, ctx: &egui::Context) {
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
        if self.window_exit_committed {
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
                if let Some(hwnd) = self.native_hwnd {
                    crate::infrastructure::windows::system_tray::show_window(hwnd);
                }
                ctx.send_viewport_cmd(egui::ViewportCommand::Visible(true));
                ctx.send_viewport_cmd(egui::ViewportCommand::Minimized(false));
                ctx.request_repaint();
            }
            Some(crate::infrastructure::windows::system_tray::TrayAction::Exit) => {
                self.tray_exit_requested = true;
                self.commit_or_defer_window_exit(ctx);
            }
            Some(crate::infrastructure::windows::system_tray::TrayAction::Activate(target)) => {
                self.activate_tray_target(&target);
                if let Some(hwnd) = self.native_hwnd {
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
        crate::infrastructure::windows::system_tray::hide_window(hwnd);
        #[cfg(all(windows, feature = "argus-experiment"))]
        self.argus_tab.hide();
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
    use super::close_routes_to_tray;

    #[test]
    fn close_paths_hide_to_tray_unless_explicit_exit_was_requested() {
        assert!(!close_routes_to_tray(false, false));
        assert!(close_routes_to_tray(true, false));
        assert!(!close_routes_to_tray(true, true));
    }
}
