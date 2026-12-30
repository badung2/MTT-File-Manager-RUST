//! Recursive toolbar name or document searches in virtual result views.

use crate::app::state::ImageViewerApp;
use crate::domain::special_paths::{
    is_virtual_path, search_base_from_view_path, search_id_from_view_path, search_view_path,
};
use rust_i18n::t;
use std::path::Path;
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

/// Typing pause before a folder search starts.
const SEARCH_DEBOUNCE: Duration = Duration::from_millis(300);

impl ImageViewerApp {
    /// "Search results in <folder>" for a search view path.
    pub(crate) fn search_view_display_name(&self, path: &str) -> Option<String> {
        let base = search_base_from_view_path(path)?;
        let folder = Path::new(base)
            .file_name()
            .map(|name| name.to_string_lossy().into_owned())
            .unwrap_or_else(|| base.to_owned());
        Some(t!("search_view.title", folder = folder).to_string())
    }

    /// Whether the active search view stopped at the result limit.
    pub(crate) fn search_view_truncated(&self) -> bool {
        search_id_from_view_path(&self.navigation_state.current_path)
            .and_then(|id| self.subtree_search.searches.get(&id))
            .is_some_and(|search| search.truncated.load(Ordering::Relaxed))
    }

    /// Restore the exact mode of a search view when switching history or tabs.
    pub(crate) fn active_local_search_contents(&self) -> bool {
        let path = &self.navigation_state.current_path;
        if let Some(id) = search_id_from_view_path(path) {
            return self
                .subtree_search
                .searches
                .get(&id)
                .map(|search| search.contents)
                .unwrap_or(self.local_search_contents);
        }
        !is_virtual_path(path) && self.local_search_contents
    }

    /// Reacts to an edit of the toolbar search text.
    pub(crate) fn on_local_search_changed(&mut self) {
        let in_search_view =
            search_id_from_view_path(&self.navigation_state.current_path).is_some();
        if self.search_query.trim().is_empty() {
            self.subtree_search.due = None;
            if in_search_view {
                self.leave_search_view();
            }
            return;
        }
        if !in_search_view && is_virtual_path(&self.navigation_state.current_path) {
            // This PC, Recycle Bin and tag views keep the plain filter.
            return;
        }
        if in_search_view {
            // Do not display superseded content hits during the debounce, or
            // allow late batches from the previous query to overwrite them.
            self.reset_search_listing();
            if let Some(search) = search_id_from_view_path(&self.navigation_state.current_path)
                .and_then(|id| self.subtree_search.searches.get_mut(&id))
            {
                // Preserve what the user typed if this tab is left before
                // the debounce expires; restoring the view uses this query.
                search.query = self.search_query.trim().to_owned();
                search.truncated = Default::default();
            }
        }
        self.subtree_search.due = Some((Instant::now() + SEARCH_DEBOUNCE, self.generation));
        self.ui_ctx.request_repaint_after(SEARCH_DEBOUNCE);
    }

    /// Enter in the search box searches without waiting for the debounce.
    pub(crate) fn submit_local_search(&mut self) {
        if self
            .subtree_search
            .due
            .take()
            .is_some_and(|(_, generation)| generation == self.generation)
        {
            self.run_subtree_search(self.active_local_search_contents());
        }
    }

    /// Starts a debounced search once it is due. Called every frame.
    pub(crate) fn poll_subtree_search(&mut self) {
        let Some((due, generation)) = self.subtree_search.due else {
            return;
        };
        if generation != self.generation {
            self.subtree_search.due = None;
            return;
        }
        let now = Instant::now();
        if now < due {
            self.ui_ctx.request_repaint_after(due - now);
            return;
        }
        self.subtree_search.due = None;
        self.run_subtree_search(self.active_local_search_contents());
    }

    pub(crate) fn toggle_local_search_mode(&mut self) {
        let path = &self.navigation_state.current_path;
        if is_virtual_path(path) && search_id_from_view_path(path).is_none() {
            return;
        }
        let contents = !self.active_local_search_contents();
        self.local_search_contents = contents;
        self.save_preferences();
        self.subtree_search.due = None;
        self.run_subtree_search(contents);
    }

    fn run_subtree_search(&mut self, contents: bool) {
        let query = self.search_query.trim().to_owned();
        if query.is_empty() {
            return;
        }
        let current = self.navigation_state.current_path.clone();
        if let Some(id) = search_id_from_view_path(&current) {
            if let Some(search) = self.subtree_search.searches.get_mut(&id) {
                search.query = query;
                search.contents = contents;
                self.setup_search_view();
                return;
            }
        }
        if is_virtual_path(&current) {
            return;
        }
        let id = self.subtree_search.add(query, contents);
        self.navigate_to(&search_view_path(id, &current));
    }

    fn leave_search_view(&mut self) {
        if let Some(base) = search_base_from_view_path(&self.navigation_state.current_path) {
            let base = base.to_owned();
            self.navigate_to(&base);
        }
    }

    /// Opens the folder that holds a search result, with the result selected.
    pub(crate) fn open_item_location(&mut self, path: &Path) {
        let Some(parent) = path.parent() else {
            return;
        };
        self.pending_select_path = Some(path.to_path_buf());
        self.navigate_to(&parent.to_string_lossy());
    }

    /// Searches again after items moved, so results show their new paths.
    pub(crate) fn rerun_search_view(&mut self) {
        if search_id_from_view_path(&self.navigation_state.current_path).is_some() {
            self.setup_search_view();
        }
    }

    /// Loads the search view at the current path; called by folder loading.
    pub(crate) fn setup_search_view(&mut self) {
        let path = self.navigation_state.current_path.clone();
        let Some(base) = search_base_from_view_path(&path).map(str::to_owned) else {
            return;
        };
        let search = search_id_from_view_path(&path)
            .and_then(|id| self.subtree_search.searches.get_mut(&id))
            .map(|search| {
                // A cancelled older job keeps its own flag. It cannot clear
                // the new job's result-limit state.
                search.truncated = Default::default();
                (search.query.clone(), search.contents, search.truncated.clone())
            });
        let Some((query, contents, truncated)) = search else {
            // A search from history or a restored session that is gone.
            self.navigate_to(&base);
            return;
        };

        self.reset_search_listing();
        self.navigation_state.path_input = self.search_view_display_name(&path).unwrap_or_default();
        self.navigation_state.is_computer_view = false;
        self.navigation_state.is_recycle_bin_view = false;
        self.active_tag_filter = None;
        self.search_query = query.clone();

        crate::workers::subtree_search_worker::spawn(
            crate::workers::subtree_search_worker::SubtreeSearchJob {
                generation: self.generation,
                base: base.into(),
                query,
                search_contents: contents,
                show_hidden: self.show_hidden_files,
                generation_tracker: self.folder_load_generation.clone(),
                sender: self.file_entry_sender.clone(),
                truncated,
                global_search: self.global_search.sender.clone(),
                ui_ctx: self.ui_ctx.clone(),
            },
        );
    }

    fn reset_search_listing(&mut self) {
        self.bump_folder_load_generation();
        self.invalidate_active_items_rebuild();
        self.clear_listing_for_navigation();
        self.total_items = 0;
        self.is_loading_folder = true;
        self.folder_load_error = None;
        self.pending_all_items_clear = false;
        self.hold_visible_items_until_load_complete = false;
        self.pending_items_rebuild = false;
        self.pending_items_count = 0;
        self.loading_started_at = Instant::now();
        self.loaded_path = self.navigation_state.current_path.clone();
    }
}
