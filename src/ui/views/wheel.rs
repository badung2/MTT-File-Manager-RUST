//! File views use Windows wheel settings rather than a fixed egui multiplier.
use eframe::egui::{InputState, MouseWheelUnit, Vec2};

#[derive(Clone, Copy)]
pub(crate) enum Axis {
    Rows,
    Horizontal,
    Columns,
}

/// Reads the user setting on actual line-wheel input, not on every paint.
fn system_scroll_count(horizontal: bool) -> u32 {
    #[cfg(windows)]
    {
        use windows::Win32::UI::WindowsAndMessaging::{
            SystemParametersInfoW, SPI_GETWHEELSCROLLCHARS, SPI_GETWHEELSCROLLLINES,
            SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS,
        };
        let action = if horizontal { SPI_GETWHEELSCROLLCHARS } else { SPI_GETWHEELSCROLLLINES };
        let mut count = 3u32;
        // SAFETY: both SPI_GET actions write one UINT into the supplied buffer.
        if unsafe { SystemParametersInfoW(action, 0, Some((&mut count as *mut u32).cast()),
            SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0)) }.is_ok() {
            return count;
        }
    }
    #[cfg(not(windows))]
    let _ = horizontal;
    3
}

/// Windows treats WHEEL_PAGESCROLL or more lines than fit as one page.
/// Whole visible strides keep a normal full-notch page aligned to row bounds.
fn page_distance(stride: f32, viewport: f32) -> f32 {
    let page = (viewport / stride).floor() * stride;
    if page > 0.0 { page } else { viewport.max(0.0) }
}

fn line_distance(count: u32, stride: f32, viewport: f32) -> f32 {
    if count == 0 { return 0.0; }
    let requested = count as f32 * stride;
    if count == u32::MAX || requested > viewport {
        page_distance(stride, viewport)
    } else {
        requested
    }
}

/// Convert a single wheel frame to logical points in the receiving file view.
/// Fractional line detents stay proportional (four quarter-notches equal one),
/// and pixel/touchpad motion is used directly, without the legacy 5× speedup.
pub(crate) fn delta(input: &InputState, axis: Axis, stride: f32, viewport: f32) -> f32 {
    if stride <= 0.0 || viewport <= 0.0 { return 0.0; }
    let mut vertical = None;
    let mut horizontal = None;
    super::common::wheel_events(input).map(|(unit, motion)| {
        let (amount, sideways) = axis_motion(axis, motion);
        if amount == 0.0 { return 0.0; }
        match unit {
            MouseWheelUnit::Point => amount,
            MouseWheelUnit::Line => {
                let count = if sideways { &mut horizontal } else { &mut vertical };
                amount * line_distance(*count.get_or_insert_with(|| system_scroll_count(sideways)), stride, viewport)
            }
            MouseWheelUnit::Page => amount * page_distance(stride, viewport),
        }
    }).sum()
}

fn axis_motion(axis: Axis, motion: Vec2) -> (f32, bool) {
    match axis {
        Axis::Rows => (motion.y, false),
        Axis::Horizontal => (motion.x, true),
        // Column-list browser scrolls horizontally on a vertical wheel too.
        Axis::Columns if motion.x.abs() > 0.01 => (motion.x, true),
        Axis::Columns => (motion.y, false),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use eframe::egui;

    #[test]
    fn native_notches_follow_rows_and_current_system_count() {
        for stride in [24.0, 32.0, 140.0] {
            for count in [1, 3, 5] {
                assert_eq!(line_distance(count, stride, 1000.0), count as f32 * stride);
            }
            assert_eq!(line_distance(0, stride, 1000.0), 0.0);
        }
        assert_eq!(line_distance(3, 24.0, 500.0), 72.0);
        assert_eq!(line_distance(u32::MAX, 24.0, 500.0), 480.0);
        assert_eq!(line_distance(50, 24.0, 500.0), 480.0);
        assert_eq!(line_distance(3, 140.0, 90.0), 90.0);
        let full = line_distance(3, 24.0, 500.0);
        assert_eq!(4.0 * (0.25 * full), full);
        assert_eq!(line_distance(3, 280.0, 900.0), 840.0);
    }

    #[test]
    fn native_axis_routing_and_precise_points_do_not_inflate() {
        assert_eq!(axis_motion(Axis::Rows, egui::vec2(-2.0, -1.0)), (-1.0, false));
        assert_eq!(axis_motion(Axis::Horizontal, egui::vec2(-2.0, -1.0)), (-2.0, true));
        assert_eq!(axis_motion(Axis::Columns, egui::vec2(0.0, -1.0)), (-1.0, false));
        assert_eq!(axis_motion(Axis::Columns, egui::vec2(-2.0, -1.0)), (-2.0, true));
        let ctx = egui::Context::default();
        let point = |delta, modifiers| egui::Event::MouseWheel {
            unit: MouseWheelUnit::Point, phase: egui::TouchPhase::Move, delta, modifiers,
        };
        let raw = egui::RawInput { events: vec![
            point(egui::vec2(-2.0, -4.5), egui::Modifiers::NONE),
            point(egui::vec2(0.0, -6.5), egui::Modifiers::SHIFT),
            point(egui::vec2(-3.0, 0.0), egui::Modifiers::ALT),
            point(egui::vec2(0.0, -100.0), egui::Modifiers::COMMAND),
        ], ..Default::default() };
        let _ = ctx.run_ui(raw, |ui| {
            assert_eq!(ui.input(|i| delta(i, Axis::Rows, 24.0, 500.0)), -7.5);
            assert_eq!(ui.input(|i| delta(i, Axis::Horizontal, 8.0, 500.0)), -8.5);
        });
    }
}
