use eframe::egui;

use crate::app::state::ImageViewerApp;

impl ImageViewerApp {
    pub(super) fn reset_hidden_workspace_if_requested(&mut self, ctx: &egui::Context) {
        use crate::app::startup_location::{remembers_workspace, REMEMBER_WORKSPACE_KEY};

        // Keep the current workspace whenever resetting it could discard a
        // live operation, confirmation, unsaved edit or tab transfer.
        let value = self.app_state_db.get_preference(REMEMBER_WORKSPACE_KEY);
        if remembers_workspace(value.as_deref())
            || self.file_work_blocks_exit()
            || self
                .file_operation_state
                .compression_progress
                .try_lock()
                .map_or(true, |p| p.is_some())
            || self
                .file_operation_state
                .extraction_progress
                .try_lock()
                .map_or(true, |p| p.is_some())
            || self.cleanup_state.is_open()
            || !self.properties_windows.is_empty()
            || self.navigation_state.show_settings_window
            || self.tab_dialog.is_some()
            || self.show_save_group_dialog
            || self.folder_export.is_some()
            || self.folder_with_selection.is_some()
            || self.network_drive_dialog_pending()
            || self.network_location_wizard_pending()
            || self.batch_rename_state.is_some()
            || self.global_search.rename_state.is_some()
            || self.renaming_state.is_some()
            || self.sidebar_renaming.is_some()
            || self.sidebar_folder_rename.is_some()
            || self
                .dual_panel_inactive_state
                .as_ref()
                .is_some_and(|panel| panel.renaming_state.is_some())
            || self.is_item_dragging
            || self.file_panel_input_blocked_by_drag_move_confirmation()
            || self.recycle_bin_repair_state.phase
                != crate::app::recycle_bin_repair_state::RepairPhase::Idle
            || crate::app::operations::tabs::transfer_pending(ctx)
            || ctx.memory(|memory| memory.top_modal_layer().is_some())
        {
            return;
        }

        let path = self.startup_location.fresh_path(&self.startup_custom_path);
        let Some(tab) = self.tab_manager.reset_workspace(&path) else {
            return;
        };
        tab.view_mode = self.view_mode_normal;
        tab.sort_mode = self.sort_mode_normal;
        tab.sort_descending = self.sort_descending_normal;
        tab.folders_position = self.folders_position_normal;
        tab.group_mode = self.group_mode_normal;
        tab.group_descending = self.group_descending_normal;
        tab.show_preview_panel = self.show_preview_panel;

        self.close_global_search();
        self.global_search.query.clear();
        self.subtree_search.due = None;
        self.subtree_search.searches.clear();
        for (_, run) in self.subtree_search.content_runs.drain() {
            let _ = run.finish(
                crate::infrastructure::windows::subtree_walk::ContentSearchStatus::Cancelled,
            );
        }
        self.pending_select_path = None;
        self.pending_recycle_bin_selection = None;
        self.pending_unlock_prompt = None;
        self.is_address_editing = false;
        self.show_address_history_menu = false;
        self.address_bar_focus_request = false;
        self.destroy_media_preview();
        #[cfg(all(windows, feature = "argus-experiment"))]
        if self.argus_tab.open {
            self.argus_tab.close();
        }
        self.sync_from_tab();
        self.reset_selection_and_search();
        // These pixels belong to the discarded workspace, not to the new tab.
        eframe::egui_wgpu::winit::invalidate_presented_frames();
    }
}
