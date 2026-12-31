//! Folder searches shown as "search results in <folder>" views.

use rustc_hash::FxHashMap;
use crate::infrastructure::windows::subtree_walk::ContentSearchRun;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;
use std::time::Instant;

pub(crate) const PREFERENCE_KEY: &str = "local_search_contents";

pub(crate) fn from_preference(value: Option<&str>) -> bool {
    value == Some("true")
}

/// One search; its view path names it by id.
pub(crate) struct SubtreeSearch {
    pub query: String,
    pub contents: bool,
    /// Set by the worker when it stopped at the result limit.
    pub truncated: Arc<AtomicBool>,
}

pub(crate) struct SubtreeSearchState {
    pub searches: FxHashMap<u64, SubtreeSearch>,
    pub content_runs: FxHashMap<usize, Arc<ContentSearchRun>>,
    pub next_id: u64,
    /// When and in which active folder-load generation the query is due.
    pub due: Option<(Instant, usize)>,
}

impl Default for SubtreeSearchState {
    fn default() -> Self {
        // Ids start from the clock so a view path kept in a restored session's
        // history never names a search made after the restart.
        let next_id = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|elapsed| elapsed.as_millis() as u64)
            .unwrap_or_default();
        Self {
            searches: FxHashMap::default(),
            content_runs: FxHashMap::default(),
            next_id,
            due: None,
        }
    }
}

impl SubtreeSearchState {
    pub(crate) fn add(&mut self, query: String, contents: bool) -> u64 {
        let id = self.next_id;
        self.next_id += 1;
        self.searches.insert(
            id,
            SubtreeSearch {
                query,
                contents,
                truncated: Arc::default(),
            },
        );
        id
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn content_mode_defaults_to_off() {
        assert!(!from_preference(None));
        assert!(!from_preference(Some("false")));
        assert!(from_preference(Some("true")));
    }

    #[test]
    fn each_search_gets_its_own_id() {
        let mut state = SubtreeSearchState::default();
        let first = state.add("a".into(), false);
        let second = state.add("b".into(), true);
        assert_ne!(first, second);
        assert_eq!(state.searches[&second].query, "b");
        assert!(!state.searches[&first].contents);
        assert!(state.searches[&second].contents);
    }
}
