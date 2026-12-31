use crate::domain::file_entry::{FileEntry, FileVersion};
use crate::infrastructure::windows::subtree_walk::{ContentSearchRun, SourcePreview};
use crate::ui::theme;
use eframe::egui;
use rust_i18n::t;

/// Source previews are produced before a search result is published. No disk
/// IO, queue, or pending tooltip from a previous path/query can occur here.
pub(crate) fn show_source_preview(
    ui: &mut egui::Ui,
    response: &egui::Response,
    item: &FileEntry,
    run: &ContentSearchRun,
) {
    let owner = response.id.with(run.generation);
    if !super::tooltip_ready(ui.ctx(), owner, &item.path, response.hovered()) {
        return;
    }
    let preview = match run.preview(&item.path, FileVersion::from(item)) {
        Ok(Some(preview)) => preview,
        Ok(None) => return, // a name-only match has no source line
        Err(()) => {
            ui.ctx().request_repaint();
            return;
        }
    };
    let Some(mouse) = ui.input(|input| input.pointer.hover_pos()) else {
        return;
    };
    // Anchor vertically to the visible row, horizontally to the pointer. A
    // popup must not cover its own hovered row and steal its hover response.
    let screen = ui.ctx().content_rect().shrink(4.0);
    let row = response.rect.intersect(screen);
    let width = screen.width().min(680.0);
    if !row.is_positive() || width < 80.0 {
        return;
    }
    let frame = super::card_frame(ui.ctx());
    let margin = frame.total_margin().sum();
    let body_font = egui::TextStyle::Body.resolve(ui.style());
    let small_font = egui::TextStyle::Small.resolve(ui.style());
    let (body_height, small_height, line_height) = ui.fonts_mut(|fonts| {
        (
            fonts.row_height(&body_font).ceil(),
            fonts.row_height(&small_font).ceil(),
            fonts.row_height(&egui::FontId::monospace(12.0)).ceil() + 2.0,
        )
    });
    // Three single-line labels, divider, frame and a few pixels of safety
    // keep the final line inside the viewport at fractional DPI.
    let overhead = body_height + small_height * 2.0 + 20.0 + margin.y;
    const GAP: f32 = 6.0;
    let (above, count) = fit_lines(
        row.top() - screen.top() - GAP,
        screen.bottom() - row.bottom() - GAP,
        overhead,
        line_height,
        preview.lines.len(),
    );
    if count == 0 {
        return; // No side has room for even the match; never overlay the row.
    }
    let anchor = egui::Rect::from_min_max(
        egui::pos2(mouse.x, row.top()),
        egui::pos2(mouse.x, row.bottom()),
    );
    let layer = egui::LayerId::new(egui::Order::Tooltip, owner.with("source-preview"));
    let mut tooltip = egui::Tooltip::always_open(ui.ctx().clone(), layer, owner, mouse);
    tooltip.popup = tooltip.popup
        .anchor(anchor)
        .align(if above { egui::RectAlign::TOP_START } else { egui::RectAlign::BOTTOM_START })
        .align_alternatives(&[])
        .gap(GAP)
        .frame(frame)
        .width(width);
    tooltip.show(|ui| {
        ui.set_width((width - margin.x).max(1.0));
        body(ui, item, &preview, count);
    });
}

fn fit_lines(above: f32, below: f32, overhead: f32, row: f32, total: usize) -> (bool, usize) {
    let capacity = |space: f32| {
        ((space - overhead).max(0.0) / row.max(1.0)).floor() as usize
    };
    let (above, below) = (capacity(above), capacity(below));
    let open_above = below < total && above > below;
    (open_above, total.min(if open_above { above } else { below }))
}

fn body(ui: &mut egui::Ui, item: &FileEntry, preview: &SourcePreview, count: usize) {
    ui.spacing_mut().item_spacing.y = 2.0;
    ui.add(egui::Label::new(egui::RichText::new(&item.name).strong()).truncate());
    ui.add(egui::Label::new(
        egui::RichText::new(item.path.to_string_lossy()).small().color(theme::secondary_text_color(ui.ctx())),
    ).truncate());
    ui.add(egui::Label::new(egui::RichText::new(t!(
        "search_view.source_preview",
        line = preview.match_line,
        count = preview.matching_lines
    )).small().color(theme::secondary_text_color(ui.ctx()))).truncate());
    ui.separator();
    let font = egui::FontId::monospace(12.0);
    let normal = egui::TextFormat {
        font_id: font.clone(),
        color: theme::text_color(ui.ctx()),
        ..Default::default()
    };
    let highlighted = egui::TextFormat {
        font_id: font.clone(),
        color: egui::Color32::from_rgb(35, 30, 0),
        background: egui::Color32::from_rgb(255, 224, 101),
        ..Default::default()
    };
    let number = egui::TextFormat {
        font_id: font,
        color: theme::secondary_text_color(ui.ctx()),
        ..Default::default()
    };
    for line in preview.lines_for_display(count) {
        let mut job = egui::text::LayoutJob::default();
        job.append(&format!("{:>5}  ", line.number), 0.0, number.clone());
        let mut start = 0;
        for range in &line.highlights {
            job.append(&line.text[start..range.start], 0.0, normal.clone());
            job.append(&line.text[range.clone()], 0.0, highlighted.clone());
            start = range.end;
        }
        job.append(&line.text[start..], 0.0, normal.clone());
        ui.add(egui::Label::new(job).truncate());
    }
}

#[cfg(test)]
mod tests {
    use super::fit_lines;

    #[test]
    fn preview_chooses_the_side_that_keeps_context_visible() {
        assert_eq!(fit_lines(100.0, 560.0, 80.0, 16.0, 30), (false, 30));
        assert_eq!(fit_lines(560.0, 100.0, 80.0, 16.0, 30), (true, 30));
        assert_eq!(fit_lines(320.0, 240.0, 80.0, 16.0, 30), (true, 15));
        assert_eq!(fit_lines(240.0, 320.0, 80.0, 16.0, 30), (false, 15));
        assert_eq!(fit_lines(560.0, 180.0, 80.0, 16.0, 3), (false, 3));
        assert_eq!(fit_lines(40.0, 50.0, 80.0, 16.0, 30), (false, 0));
    }
}
