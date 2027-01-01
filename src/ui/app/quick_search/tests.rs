use super::*;

fn backspace() -> egui::Event {
    egui::Event::Key {
        key: egui::Key::Backspace,
        physical_key: None,
        pressed: true,
        repeat: false,
        modifiers: egui::Modifiers::NONE,
    }
}

fn frame(events: Vec<egui::Event>, focused: bool) -> egui::RawInput {
    let mut raw = egui::RawInput {
        events,
        focused,
        ..Default::default()
    };
    raw.viewports
        .entry(egui::ViewportId::ROOT)
        .or_default()
        .focused = Some(focused);
    raw
}

#[test]
fn folder_typing_starts_search_only_for_text_in_the_active_window() {
    let mut shortcuts = ShortcutBindings::default();
    shortcuts.set(
        ShortcutAction::Refresh,
        ShortcutBinding::shift(egui::Key::B),
    );
    let starts = |events, focused| {
        let ctx = egui::Context::default();
        let mut starts = false;
        let _ = ctx.run_ui(frame(events, focused), |ui| {
            starts = ui.input(|input| starts_local_search(input, &shortcuts));
        });
        starts
    };
    let key = |key, modifiers| egui::Event::Key {
        key,
        physical_key: None,
        pressed: true,
        repeat: false,
        modifiers,
    };
    let text = |text: &str| egui::Event::Text(text.into());
    assert!(starts(vec![text("á"), text("b"), backspace()], true));
    assert!(starts(
        vec![key(egui::Key::A, egui::Modifiers::SHIFT), text("A")],
        true
    ));
    assert!(starts(
        vec![egui::Event::Ime(egui::ImeEvent::Commit("字".into()))],
        true
    ));
    assert!(!starts(vec![text("a")], false));
    for events in [
        vec![text(" ")],
        vec![text("\r")],
        vec![backspace()],
        vec![backspace(), text("a")],
        vec![egui::Event::Paste("file".into())],
        vec![key(egui::Key::Enter, egui::Modifiers::NONE), text("a")],
        vec![key(egui::Key::B, egui::Modifiers::SHIFT), text("B")],
        vec![key(egui::Key::A, egui::Modifiers::ALT), text("a")],
        vec![key(egui::Key::A, egui::Modifiers::CTRL), text("a")],
    ] {
        assert!(!starts(events, true));
    }
}

#[test]
fn backspace_edits_unicode_and_consumes_the_last_character_before_navigation() {
    for query in ["file", "café", "🦀", "a"] {
        let ctx = egui::Context::default();
        let mut buffer = query.to_owned();
        let mut last = Instant::now();
        let now = last + Duration::from_millis(10);
        let shortcuts = ShortcutBindings::default();
        let _ = ctx.run_ui(frame(vec![backspace()], true), |ui| {
            assert!(consume_backspace(ui.ctx(), &mut buffer, &mut last, now));
            assert!(shortcuts.backspace_is_back_alias());
            assert!(ui.input(|input| input.events.is_empty()));
        });
        let mut expected = query.to_owned();
        expected.pop();
        assert_eq!(buffer, expected);
        assert_eq!(last, now);
    }
}

#[test]
fn empty_expired_and_unfocused_searches_leave_backspace_for_other_handlers() {
    for (query, age, focused) in [
        ("", Duration::ZERO, true),
        ("file", TIMEOUT + Duration::from_millis(1), true),
        ("file", Duration::ZERO, false),
    ] {
        let ctx = egui::Context::default();
        let mut buffer = query.to_owned();
        let mut last = Instant::now();
        let now = last + age;
        let _ = ctx.run_ui(frame(vec![backspace()], focused), |ui| {
            assert!(!consume_backspace(ui.ctx(), &mut buffer, &mut last, now));
            assert!(ui.input(|i| i.key_pressed(egui::Key::Backspace)));
        });
        if age > TIMEOUT {
            assert!(buffer.is_empty());
        }
    }
}

#[test]
fn focused_text_field_keeps_backspace_and_clears_quick_search() {
    let ctx = egui::Context::default();
    let mut buffer = "query".to_owned();
    let mut text = "file".to_owned();
    let id = egui::Id::new("quick_search_text_field");
    let _ = ctx.run_ui(frame(vec![], true), |ui| {
        ui.add(egui::TextEdit::singleline(&mut text).id(id))
            .request_focus();
    });
    let mut last = Instant::now();
    let now = last;
    let _ = ctx.run_ui(frame(vec![backspace()], true), |ui| {
        assert!(ui.ctx().egui_wants_keyboard_input());
        assert!(!consume_backspace(ui.ctx(), &mut buffer, &mut last, now));
        ui.add(egui::TextEdit::singleline(&mut text).id(id));
    });
    assert!(buffer.is_empty());
    assert_eq!(text, "fil");
}

fn preedit(text: &str) -> egui::Event {
    egui::Event::Ime(egui::ImeEvent::Preedit { text: text.into(), active_range_chars: None })
}
fn commit(text: &str) -> egui::Event {
    egui::Event::Ime(egui::ImeEvent::Commit(text.into()))
}
fn typing_frame(buffer: &mut String, ime: &mut Composition, last: &mut Instant, now: Instant,
    events: Vec<egui::Event>, shortcuts: &ShortcutBindings) -> bool {
    let ctx = egui::Context::default();
    let mut changed = false;
    let _ = ctx.run_ui(frame(events, true), |ui| {
        changed = ui.input(|input| collect_typing(buffer, ime, last, &input.events, input.modifiers, shortcuts, now));
    });
    changed
}

#[test]
fn same_frame_prefix_text_and_backspace_are_edits_in_order() {
    let shortcuts = ShortcutBindings::default();
    let ctx = egui::Context::default();
    let mut buffer = String::new();
    let mut composition = Composition::default();
    let mut last = Instant::now();
    let now = last + Duration::from_millis(10);
    let events = vec![egui::Event::Text("a".into()), egui::Event::Text("b".into()), backspace()];
    let _ = ctx.run_ui(frame(events.clone(), true), |ui| {
        assert!(ui.input(|input| ordered_prefix_edit(input, &shortcuts)));
        assert!(ui.input(|input| collect_typing(&mut buffer, &mut composition, &mut last,
            &input.events, input.modifiers, &shortcuts, now)));
    });
    assert_eq!(buffer, "a");
    let ctx = egui::Context::default();
    let _ = ctx.run_ui(frame(vec![backspace(), egui::Event::Text("b".into())], true), |ui| {
        assert!(!ui.input(|input| ordered_prefix_edit(input, &shortcuts)));
    });
}

#[test]
fn korean_typeahead_previews_syllables_and_commits_without_duplication() {
    let mut ime = Composition::default();
    let mut buffer = String::new();
    let start = Instant::now();
    let mut last = start;
    let shortcuts = ShortcutBindings::default();
    let mut apply = |events, ms| typing_frame(&mut buffer, &mut ime, &mut last,
        start + Duration::from_millis(ms), events, &shortcuts);
    assert!(apply(vec![preedit("ㄱ")], 1));
    // Pure initial Jamo is not a finished syllable, even if a filename starts with it.
    assert!(preview_query("", "ㄱ").is_none());
    assert!(apply(vec![preedit("가")], 2));
    assert!(preview_query("", "가").is_some_and(|q| prefix_matches("가나다.txt", &q)));
    // Real Korean IME can commit the prior syllable and begin the next in one frame.
    assert!(apply(vec![preedit(""), commit("가"), preedit("ㄴ")], 3));
    // Time spent composing the next syllable must not expire the committed first one.
    assert!(apply(vec![preedit("나")], 2000));
    drop(apply);
    assert_eq!(buffer, "가");
    assert_eq!(preview_query(&buffer, &ime.preedit).as_deref(), Some("가나"));
    assert!(prefix_matches("가나다.txt", "가나"));
    assert!(!prefix_matches("가가.txt", "가나"));
    assert!(typing_frame(&mut buffer, &mut ime, &mut last, start + Duration::from_millis(2010),
        vec![preedit(""), egui::Event::Text("나".into()), commit("나")], &shortcuts));
    assert_eq!((buffer.as_str(), ime.preedit.as_str()), ("가나", ""));
    assert!(typing_frame(&mut buffer, &mut ime, &mut last, start + Duration::from_millis(2011),
        vec![commit("다"), commit("다")], &shortcuts));
    assert_eq!(buffer, "가나다다"); // Legitimately repeated commit events still count.
}

#[test]
fn rapid_latin_unicode_text_timeout_and_shortcuts_remain_distinct() {
    let mut ime = Composition::default();
    let mut buffer = String::new();
    let start = Instant::now();
    let mut last = start;
    let mut shortcuts = ShortcutBindings::default();
    shortcuts.set(ShortcutAction::Refresh, ShortcutBinding::shift(egui::Key::B));
    let text = |s: &str| egui::Event::Text(s.into());
    assert!(typing_frame(&mut buffer, &mut ime, &mut last, start,
        vec![text("a"), text("b"), text("c")], &shortcuts));
    assert_eq!(buffer, "abc");
    assert!(prefix_matches("ABC-file.txt", "abc"));
    let key = |key, modifiers| egui::Event::Key { key, physical_key: None,
        pressed: true, repeat: false, modifiers };
    assert!(!typing_frame(&mut buffer, &mut ime, &mut last, start + Duration::from_millis(1),
        vec![key(egui::Key::B, egui::Modifiers::SHIFT), text("B")], &shortcuts));
    assert!(!typing_frame(&mut buffer, &mut ime, &mut last, start + Duration::from_millis(2),
        vec![key(egui::Key::C, egui::Modifiers::CTRL), text("c")], &shortcuts));
    assert_eq!(buffer, "abc");
    assert!(typing_frame(&mut buffer, &mut ime, &mut last, start + TIMEOUT + Duration::from_millis(1),
        vec![text("가")], &shortcuts));
    assert_eq!(buffer, "가");
    assert!(prefix_matches("가나다.txt", "가"));
}

#[test]
fn tab_switch_rejects_late_composition_and_keeps_ctrl_shortcuts() {
    use crate::app::dual_panel::ActivePanel;
    let mut ime = Composition::default();
    ime.assign(Some((1, 1, ActivePanel::Left)));
    ime.preedit = "가".to_owned();
    ime.assign(Some((2, 2, ActivePanel::Left)));
    assert!(ime.preedit.is_empty() && ime.ignore_orphan_commit && ime.interrupt_requested);
    let mut buffer = String::new();
    let now = Instant::now();
    let mut last = now;
    let shortcuts = ShortcutBindings::default();
    assert!(!typing_frame(&mut buffer, &mut ime, &mut last, now, vec![commit("가")], &shortcuts));
    assert!(buffer.is_empty());
    assert!(typing_frame(&mut buffer, &mut ime, &mut last, now, vec![preedit("나"), commit("나")], &shortcuts));
    assert_eq!(buffer, "나");
    let key = |key, modifiers| egui::Event::Key { key, physical_key: None,
        pressed: true, repeat: false, modifiers };
    assert!(ime_uses_navigation(&[commit("나")], ""));
    assert!(composition_navigation_key(&key(egui::Key::Enter, egui::Modifiers::NONE)));
    assert!(composition_navigation_key(&backspace()));
    assert!(!composition_navigation_key(&key(egui::Key::Backspace, egui::Modifiers::CTRL)));
    assert!(!composition_navigation_key(&key(egui::Key::ArrowLeft, egui::Modifiers::ALT)));
    assert!(!composition_navigation_key(&key(egui::Key::C, egui::Modifiers::CTRL)));
}

#[test]
fn handoff_quarantines_only_previous_ime_completion_before_editor_sees_it() {
    let mut ime = Composition { ignore_orphan_commit: true, ..Default::default() };
    // Focus changed while the old list composition was queued. Its terminal
    // event must not appear in the newly focused address/search/rename editor.
    let mut events = vec![preedit(""), egui::Event::Text("가".into()), commit("가"),
        egui::Event::Text("가".into()), preedit("나"), commit("나")];
    quarantine_old_composition(&mut ime, &mut events);
    assert_eq!(events, vec![preedit("나"), commit("나")]);
    assert!(!ime.ignore_orphan_commit);
    // No terminal event was emitted when Winit interrupted the old session;
    // a new real preedit must be accepted immediately.
    ime.ignore_orphan_commit = true;
    let mut events = vec![preedit("다"), commit("다")];
    quarantine_old_composition(&mut ime, &mut events);
    assert_eq!(events, vec![preedit("다"), commit("다")]);
    // An old terminal event only consumes the pending quarantine once.
    ime.ignore_orphan_commit = true;
    let mut events = vec![commit("가")];
    quarantine_old_composition(&mut ime, &mut events);
    assert!(events.is_empty());
    let mut events = vec![commit("나")];
    quarantine_old_composition(&mut ime, &mut events);
    assert_eq!(events, vec![commit("나")]);
}

#[test]
fn first_extracted_preedit_is_owned_even_if_a_shortcut_skips_prefix_collection() {
    use crate::app::dual_panel::ActivePanel;
    let mut ime = Composition::default();
    ime.assign(Some((1, 1, ActivePanel::Left)));
    // The native event was taken out of the raw batch, but Ctrl+L returned
    // before handle_quick_search could update the visible prefix buffer.
    ime.pending_preedit = true;
    ime.assign(None);
    assert!(ime.ignore_orphan_commit && ime.interrupt_requested);
    let mut events = vec![preedit(""), commit("가")];
    quarantine_old_composition(&mut ime, &mut events);
    assert!(events.is_empty());
    assert!(!ime.pending_preedit);
}
