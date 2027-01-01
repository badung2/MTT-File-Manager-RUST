//! Route folder typing to either the local search box or per-tab name selection.
use crate::app::shortcuts::{ShortcutAction, ShortcutBinding, ShortcutBindings};
use crate::app::ImageViewerApp;
use eframe::egui;
use std::time::{Duration, Instant};
use unicode_normalization::UnicodeNormalization;

const TIMEOUT: Duration = Duration::from_millis(1500);

/// Focus the editor before shortcuts run so it receives the whole input batch,
/// including edits such as Backspace immediately after the first letter.
pub(super) fn focus_local_search_on_typing(app: &ImageViewerApp, ctx: &egui::Context) {
    if ctx.input(|input| starts_local_search(input, &app.shortcuts))
        && app.can_open_command_palette(ctx)
        && app.rectangle_selection_state.is_none()
        && !app.is_media_keyboard_focused()
    {
        crate::ui::toolbar::focus_local_search(ctx);
    }
}

fn starts_local_search(input: &egui::InputState, shortcuts: &ShortcutBindings) -> bool {
    if !input.viewport().focused.unwrap_or(false) {
        return false;
    }
    let mut modifiers = input.modifiers;
    for event in &input.events {
        match event {
            egui::Event::Key {
                key,
                pressed: true,
                modifiers: pressed_modifiers,
                ..
            } => {
                // A preceding navigation key still belongs to the file view.
                if matches!(key, egui::Key::Enter | egui::Key::Escape | egui::Key::Tab)
                    || plain_backspace(event)
                {
                    return false;
                }
                modifiers = *pressed_modifiers;
                // A remapped shortcut (e.g. Shift+letter) can also emit Text.
                let binding = ShortcutBinding::from_modifiers(*key, modifiers);
                if ShortcutAction::ALL
                    .into_iter()
                    .any(|a| shortcuts.get(a) == binding)
                {
                    return false;
                }
            }
            egui::Event::Text(text) => {
                return (modifiers.is_none() || modifiers.shift_only())
                    && text.chars().any(|c| !c.is_control() && !c.is_whitespace());
            }
            egui::Event::Ime(
                egui::ImeEvent::Commit(text) | egui::ImeEvent::Preedit { text, .. },
            ) if !text.is_empty() => {
                return true;
            }
            egui::Event::Copy | egui::Event::Cut | egui::Event::Paste(_) => return false,
            _ => {}
        }
    }
    false
}

fn plain_backspace(event: &egui::Event) -> bool {
    matches!(event, egui::Event::Key { key: egui::Key::Backspace, pressed: true, modifiers, .. }
        if modifiers.is_none())
}

// A text press before Backspace in the same frame starts an ordered prefix
// edit, not a navigation action. A Backspace before text still belongs to Back.
fn ordered_prefix_edit(input: &egui::InputState, shortcuts: &ShortcutBindings) -> bool {
    input.events.iter().any(plain_backspace) && starts_local_search(input, shortcuts)
}

/// The OS preedit is transient, never part of a saved tab's prefix buffer.
#[derive(Clone, Default)]
struct Composition {
    owner: Option<(usize, usize, crate::app::dual_panel::ActivePanel)>,
    preedit: String,
    pending_preedit: bool,
    ignore_orphan_commit: bool,
    interrupt_requested: bool,
}

fn composition_id() -> egui::Id {
    egui::Id::new("file_typeahead_ime")
}

impl Composition {
    fn assign(&mut self, owner: Option<(usize, usize, crate::app::dual_panel::ActivePanel)>) {
        if self.owner != owner {
            if !self.preedit.is_empty() || self.pending_preedit {
                self.ignore_orphan_commit = true;
                self.interrupt_requested = true;
            }
            self.preedit.clear();
            self.pending_preedit = false;
            self.owner = owner;
        }
    }
}

fn owner(app: &ImageViewerApp) -> (usize, usize, crate::app::dual_panel::ActivePanel) {
    (app.tab_manager.active().id, app.generation, app.dual_panel_active)
}

fn file_typing_allowed(app: &ImageViewerApp, ctx: &egui::Context) -> bool {
    #[cfg(all(windows, feature = "argus-experiment"))]
    if app.argus_tab.selected { return false; }
    !app.explorer_preferences.type_to_search
        && ctx.viewport_id() == egui::ViewportId::ROOT
        && ctx.input(|i| i.viewport().focused.unwrap_or(false)
            && !i.events.iter().any(|e| matches!(e, egui::Event::WindowFocused(false))))
        && app.can_open_command_palette(ctx)
        && app.rectangle_selection_state.is_none()
        && !app.is_media_keyboard_focused()
}

fn composition(ctx: &egui::Context) -> Composition {
    ctx.data(|d| d.get_temp::<Composition>(composition_id())).unwrap_or_default()
}

fn store_composition(ctx: &egui::Context, composition: Composition) {
    ctx.data_mut(|d| d.insert_temp(composition_id(), composition));
}

pub(crate) fn clear_file_typeahead_ime(ctx: &egui::Context) {
    let mut state = composition(ctx);
    state.assign(None);
    // Keep the focused editor's caret, but interrupt the native composition
    // previously owned by the file list. With no editor output, Winit disables IME.
    if std::mem::take(&mut state.interrupt_requested) {
        ctx.output_mut(|output| {
            if let Some(ime) = output.ime.as_mut() {
                ime.should_interrupt_composition = true;
            }
        });
    }
    store_composition(ctx, state);
}

/// Request actual Winit IME delivery without focusing an invisible TextEdit.
/// Do this after visible widgets have produced their own platform output.
pub(crate) fn sync_file_typeahead_ime(app: &ImageViewerApp, ctx: &egui::Context) {
    if !file_typing_allowed(app, ctx) || ctx.output(|o| o.ime.is_some()) {
        clear_file_typeahead_ime(ctx);
        return;
    }
    let mut state = composition(ctx);
    state.assign(Some(owner(app)));
    let interrupt = std::mem::take(&mut state.interrupt_requested);
    store_composition(ctx, state);
    // The file view owns the native composition candidate area; no visible
    // editor or focusable widget is created. Anchor near the listing header.
    #[cfg(windows)]
    {
        let view = ctx.viewport_rect();
        let caret = egui::Rect::from_min_size(
            view.min + egui::vec2(220.0_f32.min(view.width() * 0.3), 150.0_f32.min(view.height() * 0.25)),
            egui::vec2(2.0, 20.0),
        );
        ctx.output_mut(|o| o.ime = Some(egui::output::IMEOutput {
            rect: caret,
            cursor_rect: caret,
            should_interrupt_composition: interrupt,
        }));
    }
    #[cfg(not(windows))]
    let _ = interrupt;
}

fn ime_uses_navigation(events: &[egui::Event], preedit: &str) -> bool {
    !preedit.is_empty() || events.iter().any(|event| match event {
        egui::Event::Ime(egui::ImeEvent::Preedit { text, .. } | egui::ImeEvent::Commit(text)) => !text.is_empty(),
        _ => false,
    })
}

fn composition_navigation_key(event: &egui::Event) -> bool {
    matches!(event, egui::Event::Key { key, pressed: true, modifiers, .. }
        if (modifiers.is_none() || modifiers.shift_only()) && matches!(key,
            egui::Key::Enter | egui::Key::Escape | egui::Key::Backspace | egui::Key::Delete |
            egui::Key::Space | egui::Key::Tab | egui::Key::ArrowLeft | egui::Key::ArrowRight |
            egui::Key::ArrowUp | egui::Key::ArrowDown | egui::Key::Home | egui::Key::End |
            egui::Key::PageUp | egui::Key::PageDown))
}

/// A preedit from a previous owner can complete after a toolbar/editor gets
/// focus. Drop only that old terminal event, not a new editor composition.
fn quarantine_old_composition(state: &mut Composition, events: &mut Vec<egui::Event>) {
    if !state.ignore_orphan_commit { return; }
    // Some integrations report duplicate Text before Commit in the same
    // frame. Identify the pending terminal event before accepting new input.
    let old_commit = events.iter().take_while(|event| {
        !matches!(event, egui::Event::Ime(egui::ImeEvent::Preedit { text, .. }) if !text.is_empty())
    }).find_map(|event| match event {
        egui::Event::Ime(egui::ImeEvent::Commit(text)) => Some(text.clone()),
        _ => None,
    });
    let mut dropped_commit = false;
    events.retain(|event| {
        if !state.ignore_orphan_commit {
            // Suppress only duplicate Text belonging to the discarded completion.
            if dropped_commit && matches!(event, egui::Event::Text(text) if old_commit.as_ref() == Some(text)) {
                dropped_commit = false;
                return false;
            }
            dropped_commit = false;
            return true;
        }
        #[expect(deprecated)]
        match event {
            egui::Event::Ime(egui::ImeEvent::Preedit { text, .. }) => {
                if text.is_empty() { return false; }
                state.ignore_orphan_commit = false;
            }
            egui::Event::Ime(egui::ImeEvent::Commit(_)) => {
                dropped_commit = true;
                state.ignore_orphan_commit = false;
                return false;
            }
            egui::Event::Text(text) if old_commit.as_ref() == Some(text) => return false,
            egui::Event::Ime(egui::ImeEvent::Disabled | egui::ImeEvent::Enabled)
            | egui::Event::Text(_) => state.ignore_orphan_commit = false,
            _ => {}
        }
        true
    });
}

/// Take the list's raw IME and same-frame text/Backspace edits before a later
/// widget can obtain focus. The prefix handler receives the ordered batch once.
/// Some IMEs also send a normal navigation key alongside a commit; consume
/// only unmodified composition controls, not ordinary Ctrl/Alt shortcuts.
pub(super) fn protect_ime_input(app: &ImageViewerApp, ctx: &egui::Context) -> Option<Vec<egui::Event>> {
    let allowed = file_typing_allowed(app, ctx);
    let mut state = composition(ctx);
    state.assign(allowed.then(|| owner(app)));
    let original = ctx.input_mut(|input| {
        quarantine_old_composition(&mut state, &mut input.events);
        if !allowed { return None; }
        let has_ime = input.events.iter().any(|event| matches!(event, egui::Event::Ime(_)));
        let uses_navigation = state.pending_preedit || ime_uses_navigation(&input.events, &state.preedit);
        let prefix_edits = !has_ime && !uses_navigation && ordered_prefix_edit(input, &app.shortcuts);
        let original = (has_ime || prefix_edits).then(|| input.events.clone());
        // A shortcut or UI action can leave before prefix collection. Preserve
        // ownership of a first preedit already taken from the OS event batch.
        if has_ime {
            state.pending_preedit = input.events.iter().fold(
                state.pending_preedit || !state.preedit.is_empty(),
                |pending, event| {
                    #[expect(deprecated)]
                    match event {
                        egui::Event::Ime(egui::ImeEvent::Preedit { text, .. }) => !text.is_empty(),
                        egui::Event::Ime(egui::ImeEvent::Commit(_) | egui::ImeEvent::Disabled) => false,
                        _ => pending,
                    }
                },
            );
        }
        let committed: Vec<_> = input.events.iter().filter_map(|event| match event {
            egui::Event::Ime(egui::ImeEvent::Commit(text)) => Some(text.clone()),
            _ => None,
        }).collect();
        if has_ime || uses_navigation || prefix_edits {
            input.events.retain(|event| {
                !matches!(event, egui::Event::Ime(_))
                    && !matches!(event, egui::Event::Text(text) if committed.contains(text))
                    && !(uses_navigation && composition_navigation_key(event))
                    && !(prefix_edits && (plain_backspace(event) || matches!(event, egui::Event::Text(_))))
            });
        }
        original
    });
    store_composition(ctx, state);
    original
}

fn expire(buffer: &mut String, last_input: Instant, now: Instant) {
    if now.saturating_duration_since(last_input) > TIMEOUT {
        buffer.clear();
    }
}

fn consume_backspace(
    ctx: &egui::Context,
    buffer: &mut String,
    last_input: &mut Instant,
    now: Instant,
) -> bool {
    expire(buffer, *last_input, now);
    if ctx.egui_wants_keyboard_input() {
        buffer.clear();
        return false;
    }
    if buffer.is_empty() || !ctx.input(|i| i.viewport().focused.unwrap_or(false)) {
        return false;
    }
    let mut consumed = false;
    ctx.input_mut(|input| {
        input.events.retain(|event| {
            if plain_backspace(event) {
                buffer.pop();
                *last_input = now;
                consumed = true;
                return false;
            }
            true
        });
    });
    consumed
}

/// Run before navigation so the last character cannot also trigger GoBack.
pub(super) fn handle_backspace(app: &mut ImageViewerApp, ctx: &egui::Context) -> bool {
    let state = composition(ctx);
    if state.pending_preedit || ctx.input(|i| ime_uses_navigation(&i.events, &state.preedit)) {
        return false;
    }
    let tab = app.tab_manager.active_mut();
    let consumed = consume_backspace(
        ctx,
        &mut tab.quick_search_buffer,
        &mut tab.quick_search_last_input,
        Instant::now(),
    );
    if consumed {
        let query = app.tab_manager.active().quick_search_buffer.clone();
        perform_quick_search(app, &query);
    }
    consumed
}

fn clean_text(text: &str) -> String {
    text.chars().filter(|c| !c.is_control()).nfc().collect()
}

/// Consume all text events in order. Preedit is a replacement preview; only
/// Commit adds the finished syllable(s). Winit filters IME-processed physical
/// keys, so ordinary Text within active preedit must not be added again.
fn collect_typing(
    buffer: &mut String,
    state: &mut Composition,
    last_input: &mut Instant,
    events: &[egui::Event],
    modifiers: egui::Modifiers,
    shortcuts: &ShortcutBindings,
    now: Instant,
) -> bool {
    if state.preedit.is_empty() { expire(buffer, *last_input, now); }
    let mut text_allowed = modifiers.is_none() || modifiers.shift_only();
    let mut changed = false;
    let replay_prefix_edits = !state.pending_preedit && !events.iter().any(|event| matches!(event, egui::Event::Ime(_)));
    for event in events {
        #[expect(deprecated)] // Some integrations can still emit the explicit end event.
        match event {
            event if replay_prefix_edits && state.preedit.is_empty() && plain_backspace(event) => {
                if buffer.pop().is_some() {
                    *last_input = now;
                    changed = true;
                }
                text_allowed = true;
            }
            egui::Event::Key { key, pressed: true, modifiers, .. } => {
                let binding = ShortcutBinding::from_modifiers(*key, *modifiers);
                text_allowed = (modifiers.is_none() || modifiers.shift_only())
                    && !ShortcutAction::ALL.into_iter().any(|a| shortcuts.get(a) == binding);
            }
            egui::Event::Text(text) if text_allowed && state.preedit.is_empty() => {
                // An integration may report the same completed text through
                // both channels in one frame. The IME commit is authoritative.
                if events.iter().any(|event| matches!(event,
                    egui::Event::Ime(egui::ImeEvent::Commit(committed)) if committed == text)) {
                    continue;
                }
                let text = clean_text(text);
                if !text.is_empty() {
                    state.ignore_orphan_commit = false;
                    buffer.push_str(&text);
                    changed = true;
                    *last_input = now;
                }
            }
            egui::Event::Ime(egui::ImeEvent::Preedit { text, .. }) => {
                let preview = clean_text(text);
                if !preview.is_empty() {
                    state.ignore_orphan_commit = false;
                    *last_input = now;
                    // Diagnostic events contain counts/types only, never input text or paths.
                    if crate::infrastructure::diagnostic_logger::is_enabled() {
                        crate::infrastructure::diagnostic_logger::diag_info("file_typeahead", "ime_preedit", &[]);
                    }
                }
                if state.preedit != preview {
                    state.preedit = preview;
                    changed = true;
                }
            }
            egui::Event::Ime(egui::ImeEvent::Commit(text)) => {
                let text = clean_text(text);
                // A late commit from an interrupted tab/editor is not a new prefix.
                if !state.ignore_orphan_commit && !text.is_empty() {
                    buffer.push_str(&text);
                    changed = true;
                    *last_input = now;
                    if crate::infrastructure::diagnostic_logger::is_enabled() {
                        crate::infrastructure::diagnostic_logger::diag_info("file_typeahead", "ime_commit", &[]);
                    }
                }
                state.ignore_orphan_commit = false;
                changed |= !state.preedit.is_empty();
                state.preedit.clear();
            }
            egui::Event::Ime(egui::ImeEvent::Disabled) => {
                state.ignore_orphan_commit = false;
                changed |= !state.preedit.is_empty();
                state.preedit.clear();
            }
            _ => {}
        }
    }
    changed
}

fn partial_hangul(text: &str) -> bool {
    // A lone/incomplete Jamo is not a finished Korean prefix syllable.
    text.chars().any(|c| matches!(c, '\u{1100}'..='\u{11ff}' | '\u{3130}'..='\u{318f}' |
        '\u{a960}'..='\u{a97f}' | '\u{d7b0}'..='\u{d7ff}'))
}

fn preview_query(buffer: &str, preedit: &str) -> Option<String> {
    if partial_hangul(preedit) { return None; }
    let query = format!("{buffer}{preedit}").to_lowercase().nfc().collect::<String>();
    (!query.is_empty()).then_some(query)
}

pub(super) fn handle_quick_search(app: &mut ImageViewerApp, ctx: &egui::Context, ime_events: Option<&[egui::Event]>) {
    if !file_typing_allowed(app, ctx) {
        if ctx.egui_wants_keyboard_input() { app.tab_manager.active_mut().quick_search_buffer.clear(); }
        let mut state = composition(ctx);
        state.assign(None);
        // The native interrupt is emitted after editor widgets have rendered.
        store_composition(ctx, state);
        return;
    }
    let mut state = composition(ctx);
    let this_owner = owner(app);
    if state.owner != Some(this_owner) {
        // Do not route the old tab's in-flight IME event to a new tab.
        state.assign(Some(this_owner));
        store_composition(ctx, state);
        return;
    }
    let tab = app.tab_manager.active_mut();
    let changed = ctx.input(|input| collect_typing(
        &mut tab.quick_search_buffer, &mut state, &mut tab.quick_search_last_input,
        ime_events.unwrap_or(&input.events), input.modifiers, &app.shortcuts, Instant::now(),
    ));
    if ime_events.is_some() {
        state.pending_preedit = false; // the ordered batch now belongs to the prefix state
    }
    let query = changed.then(|| preview_query(&tab.quick_search_buffer, &state.preedit)).flatten();
    store_composition(ctx, state);
    if let Some(query) = query { perform_quick_search(app, &query); }
}

fn prefix_matches(name: &str, query: &str) -> bool {
    let name = name.to_lowercase();
    // Keep the common ASCII path as cheap as before; compare Korean canonical
    // forms without treating standalone consonants as completed syllables.
    if query.is_ascii() { name.starts_with(query) }
    else { name.nfc().collect::<String>().starts_with(query) }
}

fn perform_quick_search(app: &mut ImageViewerApp, query: &str) {
    let query = query.to_lowercase().nfc().collect::<String>();
    if query.is_empty() {
        return;
    }
    if let Some(index) = app
        .items
        .iter()
        .position(|item| prefix_matches(&item.name, &query))
    {
        app.selected_item = Some(index);
        app.selected_file = Some(app.items[index].clone());
        app.multi_selection.clear();
        app.multi_selection.insert(app.items[index].path.clone());
        app.selection_anchor = Some(index);
        app.scroll_to_selected = true;
        app.last_input = crate::app::state::LastInput::Keyboard;
    }
}

#[cfg(test)]
mod tests;
