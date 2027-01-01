//! Experimental host-scoped 1Hz ordinary resident root rendering.
//! The window remains logically hidden behind its owner-controlled native cloak. No other viewport or cold
//! startup, and no render at all unless the host finished a valid root pass.
use std::{cell::Cell, time::{Duration, Instant}};

pub type HiddenPresentHook = fn(u64, [u32; 2], bool);
#[derive(Clone, Copy, Default)]
struct Probe {
    hook: Option<HiddenPresentHook>,
    next: Option<Instant>,
    active: bool,
    ready: bool,
}
thread_local! { static PROBE: Cell<Probe> = Cell::new(Probe::default()); }

const PERIOD: Duration = Duration::from_secs(1);
pub fn resident_hidden_probe_opt_in() -> bool {
    std::env::var("MTT_RESIDENT_OWNER_CLOAK_DIAG").is_ok_and(|value|value=="1")
}
pub fn set_resident_hidden_probe(hook: Option<HiddenPresentHook>) {
    PROBE.set(Probe { hook, next: hook.map(|_| Instant::now()), ..Default::default() });
}
pub fn resident_hidden_probe_enabled() -> bool { PROBE.get().hook.is_some() }
pub fn resident_hidden_probe_repaint_after() -> Option<Duration> {
    PROBE.get().next.map(|next| next.saturating_duration_since(Instant::now()))
}
pub fn begin_resident_hidden_probe(single_root: bool, native_visible: Option<bool>) -> bool {
    let mut state=PROBE.get();
    let now=Instant::now();
    state.active=single_root && native_visible==Some(true) && state.hook.is_some()
        && state.next.is_some_and(|next| now>=next);
    state.ready=false;
    if state.active { state.next=Some(now+PERIOD); }
    PROBE.set(state);
    state.active
}
pub fn resident_hidden_probe_active() -> bool { PROBE.get().active }
pub fn mark_resident_hidden_probe_ready() {
    let mut state=PROBE.get();
    state.ready=state.active && state.hook.is_some();
    PROBE.set(state);
}
pub fn resident_hidden_probe_ready() -> bool {
    let state=PROBE.get();state.active && state.ready && state.hook.is_some()
}
pub fn end_resident_hidden_probe() {
    let mut state=PROBE.get();state.active=false;state.ready=false;PROBE.set(state);
}
pub(crate) fn record_hidden_probe_present(serial: u64, size: [u32; 2], composed: bool) {
    let state=PROBE.get();
    if state.active && state.ready {
        if let Some(hook)=state.hook { hook(serial,size,composed); }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn hidden_probe_is_explicit_root_only_and_never_paints_before_ready() {
        set_resident_hidden_probe(None);
        assert!(!begin_resident_hidden_probe(true,Some(false)));
        set_resident_hidden_probe(Some(|_,_,_|{}));
        // Make the already elapsed timer deterministic without sleeping.
        let mut state=PROBE.get();state.next=Some(Instant::now());PROBE.set(state);
        assert!(!begin_resident_hidden_probe(false,Some(true)));
        assert!(!begin_resident_hidden_probe(true,Some(false)));
        assert!(!begin_resident_hidden_probe(true,None));
        assert!(begin_resident_hidden_probe(true,Some(true)));
        assert!(!resident_hidden_probe_ready());
        mark_resident_hidden_probe_ready();
        assert!(resident_hidden_probe_ready());
        end_resident_hidden_probe();
        assert!(!resident_hidden_probe_ready());
        assert!(!begin_resident_hidden_probe(true,Some(true)));
        set_resident_hidden_probe(None);
    }
}
