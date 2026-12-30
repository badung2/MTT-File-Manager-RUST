use super::TabBarAction;
use crate::infrastructure::windows::window_subclass::{
    clear_caption_drag_region, is_native_caption_drag_enabled, set_caption_drag_region_px,
};
use eframe::egui::{self, Color32, CornerRadius, Stroke, Vec2};

pub(super) const ARGUS_TAB_WIDTH: f32 = 126.0;

#[allow(clippy::too_many_arguments)]
pub(super) fn render_new_tab_and_drag_area(
    ui: &mut egui::Ui,
    ctx: &egui::Context,
    tab_height: f32,
    window_controls_width: f32,
    inactive_bg: Color32,
    hover_bg: Color32,
    text_color: Color32,
    tab_reorder_active: bool,
    _argus: (bool, bool),
    _backgrounds: &super::TabBackgrounds,
) -> TabBarAction {
    #[cfg(all(windows, feature = "argus-experiment"))]
    let utility = if _argus.0 {
        let (rect, tab) = ui.allocate_exact_size(Vec2::new(ARGUS_TAB_WIDTH, tab_height), egui::Sense::hover());
        let close_rect = egui::Rect::from_center_size(
            rect.right_center() - Vec2::new(16.0, 0.0), Vec2::splat(22.0)
        );
        let main_rect = egui::Rect::from_min_max(rect.min, egui::pos2(close_rect.left(), rect.bottom()));
        let select = ui.interact(main_rect, tab.id.with("argus-select"), egui::Sense::click());
        let close = ui.interact(close_rect, tab.id.with("argus-close"), egui::Sense::click());
        select.widget_info(|| egui::WidgetInfo::labeled(egui::WidgetType::Button, ui.is_enabled(), rust_i18n::t!("tabs.task_manager")));
        close.widget_info(|| egui::WidgetInfo::labeled(egui::WidgetType::Button, ui.is_enabled(), rust_i18n::t!("tabs.argus_close")));
        _backgrounds.paint(ui, rect, &tab, _argus.1, false, false);
        if close.hovered() {
            ui.painter().rect_filled(close_rect, CornerRadius::same(4), hover_bg);
        }
        let text_style = egui::TextStyle::Body.resolve(ui.style());
        ui.painter().text(main_rect.center(), egui::Align2::CENTER_CENTER,
            rust_i18n::t!("tabs.task_manager"), text_style.clone(), text_color);
        ui.painter().text(close_rect.center(), egui::Align2::CENTER_CENTER,
            "×", text_style, text_color);
        if close.on_hover_text(rust_i18n::t!("tabs.close")).clicked() {
            TabBarAction::ArgusClose
        } else if select.clicked() {
            TabBarAction::ArgusSwitch
        } else {
            TabBarAction::None
        }
    } else {
        TabBarAction::None
    };

    let new_tab_btn_width = super::strip::NEW_TAB_WIDTH;
    let (new_tab_rect, new_tab_response) = ui.allocate_exact_size(
        Vec2::new(new_tab_btn_width, tab_height),
        egui::Sense::click(),
    );

    new_tab_response.widget_info(|| egui::WidgetInfo::labeled(
        egui::WidgetType::Button,
        ui.is_enabled(),
        rust_i18n::t!("tabs.new_button"),
    ));
    let new_tab_clicked = new_tab_response.clicked();
    let (find_rect, find) = ui.allocate_exact_size(new_tab_rect.size(), egui::Sense::click());
    if find.hovered() {
        ui.painter()
            .rect_filled(find_rect.shrink(4.0), 4.0, hover_bg);
    }
    use crate::ui::components::settings_ui::{paint_icon, SettingsIcon};
    paint_icon(
        ui.painter(),
        SettingsIcon::Search,
        find_rect.center(),
        15.0,
        text_color,
    );
    let find_clicked = find.on_hover_text(rust_i18n::t!("tabs.find")).clicked();

    let remaining_width = ui.available_width() - window_controls_width;
    let tab_reorder_dragging = ctx
        .data(|data| data.get_temp::<usize>(egui::Id::new("tab_reorder_drag")))
        .is_some();
    // Modal backgrounds disable the root UI before rendering this strip.
    // Native caption hit-tests bypass egui entirely: do not publish that
    // region while disabled (a settings header or its X may overlap it).
    let caption_blocked = !ui.is_enabled() || egui::Popup::is_any_open(ctx);
    if remaining_width > 0.0 {
        let native_caption_drag = is_native_caption_drag_enabled();
        let sense = if native_caption_drag {
            egui::Sense::hover()
        } else {
            egui::Sense::click_and_drag()
        };
        let (drag_rect, drag_response) =
            ui.allocate_exact_size(Vec2::new(remaining_width, tab_height), sense);

        ui.painter().rect_filled(drag_rect, 0.0, inactive_bg);

        // Native caption clicks bypass egui. Keep this strip in the client area
        // while a popup is open so clicking it can dismiss the popup normally.
        if tab_reorder_active || tab_reorder_dragging || caption_blocked {
            clear_caption_drag_region();
        } else {
            let ppp = ctx.pixels_per_point();
            set_caption_drag_region_px(
                (drag_rect.min.x * ppp).round() as i32,
                (drag_rect.min.y * ppp).round() as i32,
                (drag_rect.width() * ppp).round() as i32,
                (drag_rect.height() * ppp).round() as i32,
            );
        }

        // Fallback path for environments where native caption drag is disabled.
        if !tab_reorder_active
            && !tab_reorder_dragging
            && !caption_blocked
            && !native_caption_drag
            && (drag_response.drag_started() || drag_response.dragged())
        {
            ctx.send_viewport_cmd(egui::ViewportCommand::StartDrag);
        }
    } else {
        clear_caption_drag_region();
    }

    // Keep "+" as a button, not as another tab.
    // Draw hover only to avoid visual seam with rounded tabs.
    if new_tab_response.hovered() {
        ui.painter().rect_filled(
            new_tab_rect.shrink2(Vec2::splat(4.0)),
            CornerRadius::same(4),
            hover_bg,
        );
    }

    let plus_center = new_tab_rect.center();
    let plus_size = 10.0;
    let plus_stroke = Stroke::new(1.0, text_color);
    ui.painter().line_segment(
        [
            plus_center + Vec2::new(-plus_size / 2.0, 0.0),
            plus_center + Vec2::new(plus_size / 2.0, 0.0),
        ],
        plus_stroke,
    );
    ui.painter().line_segment(
        [
            plus_center + Vec2::new(0.0, -plus_size / 2.0),
            plus_center + Vec2::new(0.0, plus_size / 2.0),
        ],
        plus_stroke,
    );

    #[cfg(all(windows, feature = "argus-experiment"))]
    {
        let mut action = utility;
        egui::Popup::menu(&new_tab_response)
            .close_behavior(egui::PopupCloseBehavior::CloseOnClick)
            .show(|ui| {
                if ui.button(rust_i18n::t!("tabs.explorer")).clicked() {
                    action = TabBarAction::NewTab;
                }
                if ui.button(rust_i18n::t!("tabs.task_manager")).clicked() {
                    action = TabBarAction::ArgusOpen;
                }
            });
        if !matches!(action, TabBarAction::None) {
            return action;
        }
    }

    if new_tab_clicked && !cfg!(all(windows, feature = "argus-experiment")) {
        TabBarAction::NewTab
    } else if find_clicked {
        TabBarAction::FindTab
    } else {
        TabBarAction::None
    }
}
