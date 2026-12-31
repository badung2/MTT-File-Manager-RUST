// Deduplicate actual pixel positions only while the window still owns a
// valid cached position. The Windows event loop resets it on leave/focus loss
// and reentry before delivering a client mouse button.
pub(crate) fn record<T: Copy + PartialEq>(last: &mut Option<T>, position: T) -> bool {
    let changed = *last != Some(position);
    *last = Some(position);
    changed
}

#[cfg(test)]
mod tests {
    use super::record;

    #[test]
    fn same_coordinate_reentry_restores_position_before_button_once() {
        let xy = (897, 39);
        let mut cached = Some(xy);
        assert!(!record(&mut cached, xy));
        // CursorLeft and true reentry reset the existing cache.
        cached = None;
        assert!(record(&mut cached, xy));
        // The subsequent physical button at the same coordinate adds no move.
        assert!(!record(&mut cached, xy));
    }

    #[test]
    fn stationary_button_after_focus_loss_restores_missing_pointer_position() {
        let xy = (897, 39);
        let mut cached = Some(xy);
        let _ = cached.take();
        // No intervening native mouse move: use actual button LPARAM.
        assert!(record(&mut cached, xy));
        assert!(!record(&mut cached, xy));
    }

    #[test]
    fn normal_and_captured_outside_client_positions_keep_existing_deduplication() {
        let mut cached = None;
        for xy in [(0, 0), (120, 14), (-19, 14), (-19, -17)] {
            assert!(record(&mut cached, xy));
            assert!(!record(&mut cached, xy));
        }
    }
}
