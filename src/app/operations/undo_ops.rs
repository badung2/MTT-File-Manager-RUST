//! Reverses the most recent recorded file operation of this session.

use crate::app::ImageViewerApp;
use crate::domain::undo::{reverse_renames, UndoEntry};
use crate::workers::file_operation_worker::FileOperationRequest;
use std::path::PathBuf;

impl ImageViewerApp {
    /// Keeps a finished operation for undo.
    pub(crate) fn record_undo(&mut self, entry: UndoEntry) {
        self.undo_history.record(entry);
    }

    pub(crate) fn finish_undo_delete(&mut self, restored: Vec<PathBuf>) {
        self.notifications
            .success(rust_i18n::t!("undo.delete_completed", count = restored.len()).to_string());
    }

    pub(crate) fn can_undo_last_operation(&self) -> bool {
        self.undo_history.can_undo()
    }

    /// An operation still in the worker may not be recorded yet, so the last
    /// entry might not be the most recent change: undo waits for it.
    pub(crate) fn undo_waits_for_operation(&self) -> bool {
        self.file_operation_state.file_ops_in_progress > 0
    }

    /// The worker checks every item again before reversing it and never
    /// replaces an existing item, so a stale entry fails instead of overwriting.
    pub(crate) fn undo_last_operation(&mut self) {
        if self.undo_history.can_undo() && self.undo_waits_for_operation() {
            self.notifications
                .info(rust_i18n::t!("undo.wait_for_operation").to_string());
            return;
        }
        let Some(entry) = self.undo_history.take_last() else {
            self.notifications
                .info(rust_i18n::t!("undo.nothing_to_undo").to_string());
            return;
        };
        let request = match entry {
            UndoEntry::Rename(items) => {
                if reverse_renames(&items).is_empty() {
                    self.notifications
                        .warning(rust_i18n::t!("undo.unavailable").to_string());
                    return;
                }
                FileOperationRequest::undo_rename(items, self.shell_op_hwnd())
            }
            UndoEntry::Move { items, left_behind } => {
                if left_behind > 0 {
                    self.notifications.warning(
                        rust_i18n::t!("undo.move_left_behind", count = left_behind).to_string(),
                    );
                }
                if items.is_empty() {
                    return;
                }
                FileOperationRequest::UndoMove {
                    items,
                    created_folder: None,
                }
            }
            UndoEntry::FolderWithSelection {
                path,
                identity,
                items,
                left_behind,
            } => {
                if left_behind > 0 {
                    self.notifications.warning(
                        rust_i18n::t!("undo.move_left_behind", count = left_behind).to_string(),
                    );
                }
                FileOperationRequest::UndoMove {
                    items,
                    created_folder: Some((path, identity)),
                }
            }
            UndoEntry::Copy {
                items,
                left_behind,
                finished_at,
            } => {
                if left_behind > 0 {
                    self.notifications.warning(
                        rust_i18n::t!("undo.copy_left_behind", count = left_behind).to_string(),
                    );
                }
                if items.is_empty() {
                    return;
                }
                FileOperationRequest::UndoCopy {
                    items,
                    finished_at,
                    hwnd: crate::workers::file_operation_worker::SendHwnd(self.shell_op_hwnd()),
                }
            }
            UndoEntry::Delete {
                items,
                left_behind,
                tags,
            } => {
                if left_behind > 0 {
                    self.notifications.warning(
                        rust_i18n::t!("undo.delete_left_behind", count = left_behind).to_string(),
                    );
                }
                if items.is_empty() {
                    return;
                }
                self.undo_history.hold_tags(tags);
                FileOperationRequest::UndoDelete { items }
            }
            UndoEntry::NewFolder { path, identity } => {
                FileOperationRequest::UndoNewFolder { path, identity }
            }
        };
        self.file_operation_state.file_ops_in_progress += 1;
        if self
            .file_operation_state
            .file_op_sender
            .send(request)
            .is_err()
        {
            self.file_operation_state.file_ops_in_progress = self
                .file_operation_state
                .file_ops_in_progress
                .saturating_sub(1);
            log::warn!("[FileOps] worker channel closed on undo");
        }
    }
}
