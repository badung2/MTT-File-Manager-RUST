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
    let width = (ui.ctx().content_rect().width() - 24.0).clamp(180.0, 680.0);
    let layer = egui::LayerId::new(egui::Order::Tooltip, owner.with("source-preview"));
    let mut tooltip = egui::Tooltip::always_open(ui.ctx().clone(), layer, owner, mouse);
    tooltip.popup = tooltip.popup.frame(super::card_frame(ui.ctx())).width(width);
    tooltip.show(|ui| {
        ui.set_width(width - 24.0);
        body(ui, item, &preview);
    });
}

fn body(ui: &mut egui::Ui, item: &FileEntry, preview: &SourcePreview) {
    ui.spacing_mut().item_spacing.y = 2.0;
    ui.label(egui::RichText::new(&item.name).strong());
    ui.add(egui::Label::new(
        egui::RichText::new(item.path.to_string_lossy()).small().color(theme::secondary_text_color(ui.ctx())),
    ).truncate());
    ui.label(egui::RichText::new(t!(
        "search_view.source_preview",
        line = preview.match_line,
        count = preview.matching_lines
    )).small().color(theme::secondary_text_color(ui.ctx())));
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
    for line in &preview.lines {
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
