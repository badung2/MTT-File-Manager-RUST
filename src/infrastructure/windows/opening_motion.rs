//! Optional native compositor opening motion for the existing DX12 root visual.
//! A DComp visual is not the whole HWND; independently hosted children must not
//! fade separately from their parent. No window style/position changes or sleeps.

use windows::core::BOOL;
use std::{cell::RefCell, time::{Duration, Instant}};
use windows::Win32::Foundation::{HWND, LPARAM, RECT, WPARAM};
use windows::Win32::UI::WindowsAndMessaging::{
    EnumChildWindows, EnumWindows, GetClientRect, GetWindow, GetWindowLongPtrW, IsIconic, IsWindowVisible, IsZoomed, KillTimer, PostMessageW, SetTimer, WM_APP,
    SystemParametersInfoW, ANIMATIONINFO, GW_OWNER, GWL_EXSTYLE,
    SPI_GETANIMATION, SPI_GETCLIENTAREAANIMATION, SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS,
    WS_EX_NOREDIRECTIONBITMAP,
};

pub(crate) fn system_animation_enabled() -> bool {
    let mut client = BOOL(0);
    let mut animation = ANIMATIONINFO { cbSize: std::mem::size_of::<ANIMATIONINFO>() as u32, iMinAnimate: 0 };
    // Both documented SPI_GET operations write only to these local buffers.
    // Unknown or disabled OS preference means no application-added motion.
    let settings_read = unsafe {
        SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0,
            Some((&mut client as *mut BOOL).cast()), SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0)).is_ok()
            && SystemParametersInfoW(SPI_GETANIMATION, animation.cbSize,
                Some((&mut animation as *mut ANIMATIONINFO).cast()), SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0)).is_ok()
    };
    settings_read && client.as_bool() && animation.iMinAnimate != 0
}

pub(crate) fn supports(hwnd: HWND) -> bool {
    // The redirecting HWND path may already get a normal DWM transition.
    // The host opts in only for its exact no-redirection DComp visual.
    !hwnd.is_invalid()
        && (unsafe { GetWindowLongPtrW(hwnd, GWL_EXSTYLE) } as u32 & WS_EX_NOREDIRECTIONBITMAP.0) != 0
        && eframe::wgpu::hal::dx12::opening_visual_available(hwnd.0 as isize)
}

pub(crate) fn independent_surface_visible(owner: HWND) -> bool {
    // Tracked owned video popups can be hidden right now but want to show as
    // soon as their owner does. Do not animate the root alone in that case.
    if super::owned_surface::has_wanted_surface(owner) {
        return true;
    }
    unsafe extern "system" fn child(hwnd: HWND, param: LPARAM) -> BOOL {
        if unsafe { IsWindowVisible(hwnd) }.as_bool() {
            unsafe { *(param.0 as *mut bool) = true; }
            return false.into();
        }
        true.into()
    }
    struct Owned { owner: HWND, visible: bool }
    unsafe extern "system" fn owned(hwnd: HWND, param: LPARAM) -> BOOL {
        let state = unsafe { &mut *(param.0 as *mut Owned) };
        if unsafe { IsWindowVisible(hwnd) }.as_bool()
            && unsafe { GetWindow(hwnd, GW_OWNER) }.is_ok_and(|parent| parent == state.owner)
        {
            state.visible = true;
            return false.into();
        }
        true.into()
    }
    let mut has_child = false;
    unsafe { let _ = EnumChildWindows(Some(owner), Some(child), LPARAM((&mut has_child as *mut bool) as isize)); }
    if has_child { return true; }
    let mut state = Owned { owner, visible: false };
    unsafe { let _ = EnumWindows(Some(owned), LPARAM((&mut state as *mut Owned) as isize)); }
    state.visible
}

pub(crate) fn start(hwnd: HWND) -> bool {
    supports(hwnd) && system_animation_enabled()
        && !independent_surface_visible(hwnd)
        && eframe::wgpu::hal::dx12::animate_opening_for_window(hwnd.0 as isize)
}

pub(crate) fn active(hwnd: HWND) -> bool {
    eframe::wgpu::hal::dx12::opening_animation_active(hwnd.0 as isize)
}

pub(crate) fn finish(hwnd: HWND) {
    cancel_resident(hwnd);
    eframe::wgpu::hal::dx12::finish_opening_for_window(hwnd.0 as isize);
}

/// Posted by the present hook, processed by the existing root HWND subclass.
/// The generation is checked; WM_APP messages alone cannot complete a fade.
pub(crate) const READY_MESSAGE: u32 = WM_APP + 0x3A5;
pub(crate) const MAX_PREARM: Duration = eframe::wgpu::hal::dx12::OPENING_PREARM_DURATION;
pub(crate) const TIMEOUT_TIMER_ID: usize = 0x4D54543A;

#[derive(Clone, Copy)]
struct HiddenTarget { hwnd: HWND, expect_maximized: bool }
#[derive(Clone, Copy)]
struct Pending {
    target: HiddenTarget,
    generation: usize,
    since: Instant,
    after_serial: Option<u64>,
    posted: bool,
}

impl Pending {
    fn fresh(self, serial: u64) -> bool {
        self.after_serial.is_some_and(|baseline| serial > baseline)
    }
    fn accepts_ready(self, hwnd: HWND, generation: usize) -> bool {
        self.target.hwnd == hwnd && self.generation == generation && self.posted
    }
    fn expired(self, now: Instant) -> bool {
        now.saturating_duration_since(self.since) >= MAX_PREARM
    }
}

#[derive(Default)]
struct ResidentOpening {
    target: Option<HiddenTarget>,
    pending: Option<Pending>,
    generation: usize,
}

thread_local! { static RESIDENT: RefCell<ResidentOpening> = RefCell::new(ResidentOpening::default()); }

/// Only the owning application's actual hide path can mark an eligible root.
/// A login-hidden startup may not have created its DComp surface yet; check
/// the exact registered visual again at the user's actual open request.
pub(crate) fn remember_hidden(hwnd: HWND, eligible: bool, expect_maximized: bool) {
    RESIDENT.with(|state| state.borrow_mut().target = eligible.then_some(HiddenTarget { hwnd, expect_maximized }));
    eframe::egui_wgpu::winit::set_root_present_hook(eligible.then_some(on_root_present as fn(u64, [u32; 2])));
}

/// Normal tray/open entry only. The hidden HWND remains hidden until the
/// existing native ShowWindow call. Keep its visual at the visible initial
/// opacity before showing, rather than running an animation during a wait or
/// displaying a full frame and then dimming it again. No DWM cloak or focus change.
pub(crate) fn prepare_resident(hwnd: HWND) {
    let target = RESIDENT.with(|state| {
        let state = state.borrow();
        state.target.filter(|target| target.hwnd == hwnd && state.pending.is_none())
    });
    let Some(target) = target else { return; };
    if unsafe { IsWindowVisible(hwnd).as_bool() || IsIconic(hwnd).as_bool() }
        || !supports(hwnd) || !system_animation_enabled() || independent_surface_visible(hwnd)
    { return; }
    let since = Instant::now();
    if !eframe::wgpu::hal::dx12::prepare_opening_for_window(hwnd.0 as isize) { return; }
    if since.elapsed() >= MAX_PREARM {
        eframe::wgpu::hal::dx12::finish_opening_for_window(hwnd.0 as isize);
        return;
    }
    RESIDENT.with(|state| {
        let mut state = state.borrow_mut();
        state.generation = state.generation.wrapping_add(1).max(1);
        state.pending = Some(Pending { target, generation: state.generation, since, after_serial: None, posted: false });
    });
    // Native one-shot guard is useful even when the renderer never reaches
    // another logic/paint callback. The timer is killed on ready/cancel.
    if unsafe { SetTimer(Some(hwnd), TIMEOUT_TIMER_ID, MAX_PREARM.as_millis() as u32, None) } == 0 {
        finish(hwnd);
        return;
    }
    log::info!("[OPENING] resident compositor pre-armed");
}

/// Called after the actual existing Open action (including any saved maximize
/// command) is consumed. Never accept a stale present from the hidden session.
pub(crate) fn arm_resident(hwnd: HWND) -> bool {
    RESIDENT.with(|state| {
        let mut state = state.borrow_mut();
        let Some(pending) = state.pending.as_mut().filter(|p| p.target.hwnd == hwnd) else { return false; };
        if pending.after_serial.is_some() { return false; }
        pending.after_serial = Some(eframe::egui_wgpu::winit::last_root_present_serial());
        // The first native ShowWindow may already have invalidated/presented
        // an otherwise identical frame before this Open action was consumed.
        // Make the existing repaint carry a truly fresh post-arm Present.
        eframe::egui_wgpu::winit::invalidate_presented_frames();
        true
    })
}

fn at_final_client(target: HiddenTarget, presented: [u32; 2]) -> bool {
    let mut client = RECT::default();
    unsafe {
        IsWindowVisible(target.hwnd).as_bool()
            && !IsIconic(target.hwnd).as_bool()
            && (!target.expect_maximized || IsZoomed(target.hwnd).as_bool())
            && GetClientRect(target.hwnd, &mut client).is_ok()
            && client.right > client.left && client.bottom > client.top
            && presented == [(client.right - client.left) as u32, (client.bottom - client.top) as u32]
    }
}

fn on_root_present(serial: u64, size: [u32; 2]) {
    let pending = RESIDENT.with(|state| state.borrow().pending);
    let Some(pending) = pending.filter(|p| !p.posted && p.fresh(serial)) else { return; };
    if !at_final_client(pending.target, size) { return; }
    // Inside the renderer, only enqueue a native message. No synchronous
    // window redraw, composition commit, or UI mutation while painting.
    RESIDENT.with(|state| {
        if let Some(p) = state.borrow_mut().pending.as_mut().filter(|p| p.generation == pending.generation) { p.posted = true; }
    });
    if unsafe { PostMessageW(Some(pending.target.hwnd), READY_MESSAGE, WPARAM(pending.generation), LPARAM(0)) }.is_err() {
        RESIDENT.with(|state| {
            if let Some(p) = state.borrow_mut().pending.as_mut().filter(|p| p.generation == pending.generation) { p.posted = false; }
        });
    }
}

pub(crate) fn handle_ready(hwnd: HWND, generation: usize) {
    let pending = RESIDENT.with(|state| state.borrow().pending);
    let Some(pending) = pending.filter(|p| p.accepts_ready(hwnd, generation)) else { return; };
    if pending.expired(Instant::now()) { expire(hwnd); return; }
    if !pending.fresh(eframe::egui_wgpu::winit::last_root_present_serial())
        || !eframe::egui_wgpu::winit::last_root_present_size().is_some_and(|size| at_final_client(pending.target, size))
    {
        RESIDENT.with(|state| {
            if let Some(p) = state.borrow_mut().pending.as_mut().filter(|p| p.generation == generation) { p.posted = false; }
        });
        return;
    }
    cancel_resident(hwnd); // Clear pending before the native compositor call.
    // A recreated surface is already opaque; do not dim it after its first
    // full-bright present. Only animate the exact still-pre-armed visual.
    let started = eframe::wgpu::hal::dx12::opening_visual_prepared(hwnd.0 as isize) && start(hwnd);
    if !started { eframe::wgpu::hal::dx12::finish_opening_for_window(hwnd.0 as isize); }
    log::info!("[OPENING] resident compositor_motion={started} ready_ms={}", pending.since.elapsed().as_millis());
}

fn cancel_resident(hwnd: HWND) {
    let cancelled = RESIDENT.with(|state| {
        let mut state = state.borrow_mut();
        if state.pending.is_some_and(|p| p.target.hwnd == hwnd) { state.pending = None; true } else { false }
    });
    if cancelled { unsafe { let _ = KillTimer(Some(hwnd), TIMEOUT_TIMER_ID); } }
}

/// A dedicated one-shot native timer, the UI repaint deadline and the
/// existing tray timer provide a fail-open.
/// No extra animation frames or waits are requested. A hidden/failed surface
/// must never remain permanently at the pre-armed opacity.
pub(crate) fn expire(hwnd: HWND) {
    let timed_out = RESIDENT.with(|state| state.borrow().pending.is_some_and(|p| p.target.hwnd == hwnd && p.expired(Instant::now())));
    if timed_out {
        finish(hwnd);
        log::info!("[OPENING] resident pre-arm deadline; restored full opacity");
    }
}

pub(crate) fn handle_timeout(hwnd: HWND) {
    let pending = RESIDENT.with(|state| state.borrow().pending.filter(|p| p.target.hwnd == hwnd));
    if pending.is_none() {
        unsafe { let _ = KillTimer(Some(hwnd), TIMEOUT_TIMER_ID); }
    } else {
        // KillTimer does not purge a previously posted WM_TIMER. A stale
        // message after rapid close/reopen must not end the next generation.
        expire(hwnd);
    }
}

pub(crate) fn forget(hwnd: HWND) {
    cancel_resident(hwnd);
    RESIDENT.with(|state| {
        let mut state = state.borrow_mut();
        if state.target.is_some_and(|target| target.hwnd == hwnd) { state.target = None; }
    });
    eframe::egui_wgpu::winit::set_root_present_hook(None);
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn resident_open_does_not_accept_the_old_frame_or_a_frame_before_arming() {
        let mut p = Pending { target: HiddenTarget { hwnd: HWND::default(), expect_maximized: false },
            generation: 3, since: Instant::now(), after_serial: None, posted: false };
        assert!(!p.fresh(8));
        p.after_serial = Some(8);
        assert!(!p.fresh(7));
        assert!(!p.fresh(8));
        assert!(p.fresh(9));
    }
    #[test]
    fn stale_generation_or_timer_cannot_complete_the_next_open() {
        let hwnd = HWND(1 as *mut _);
        let now = Instant::now();
        let mut p = Pending { target: HiddenTarget { hwnd, expect_maximized: false },
            generation: 9, since: now, after_serial: Some(3), posted: false };
        assert!(!p.accepts_ready(hwnd, 9));
        p.posted = true;
        assert!(!p.accepts_ready(hwnd, 8));
        assert!(!p.accepts_ready(HWND(2 as *mut _), 9));
        assert!(p.accepts_ready(hwnd, 9));
        assert!(!p.expired(now + MAX_PREARM - Duration::from_millis(1)));
        assert!(p.expired(now + MAX_PREARM));
    }
}
