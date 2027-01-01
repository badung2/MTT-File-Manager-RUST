//! Optional native compositor opening motion for the existing DX12 root visual.
//! A DComp visual is not the whole HWND; independently hosted children must not
//! fade separately from their parent. A short native cloak holds an eligible
//! resident root only until its real queued rendering and DWM work completes.

use windows::core::BOOL;
use std::{cell::{Cell, RefCell}, sync::{Arc, atomic::{AtomicBool, AtomicU8, Ordering}}, time::{Duration, Instant}};
use windows::Win32::Foundation::{HWND, LPARAM, RECT, WPARAM};
use windows::Win32::Graphics::Dwm::DwmFlush;
use windows::Win32::System::SystemServices::{MK_LBUTTON, MK_RBUTTON, MK_MBUTTON, MK_XBUTTON1, MK_XBUTTON2};
use windows::Win32::UI::Input::KeyboardAndMouse::{GetLastInputInfo, LASTINPUTINFO};
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::WindowsAndMessaging::{
    EnumChildWindows, EnumWindows, GetClientRect, GetForegroundWindow, GetWindow, GetWindowLongPtrW, GetWindowThreadProcessId, IsIconic, IsWindowVisible, IsZoomed, KillTimer, PostMessageW, SetForegroundWindow, SetTimer, WM_APP,
    SystemParametersInfoW, ANIMATIONINFO, GW_OWNER, GWL_EXSTYLE,
    SPI_GETANIMATION, SPI_GETCLIENTAREAANIMATION, SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS,
    WS_EX_NOREDIRECTIONBITMAP, GetWindowRect, SWP_NOSIZE, WINDOWPOS,
    WM_MOUSEMOVE, WM_NCMOUSEMOVE, WM_LBUTTONDOWN, WM_RBUTTONDOWN, WM_MBUTTONDOWN,
    WM_XBUTTONDOWN, WM_LBUTTONDBLCLK, WM_RBUTTONDBLCLK, WM_MBUTTONDBLCLK, WM_XBUTTONDBLCLK,
    WM_NCLBUTTONDOWN, WM_NCRBUTTONDOWN, WM_NCMBUTTONDOWN, WM_NCXBUTTONDOWN,
    WM_NCLBUTTONDBLCLK, WM_NCRBUTTONDBLCLK, WM_NCMBUTTONDBLCLK, WM_NCXBUTTONDBLCLK,
    WM_MOUSEWHEEL, WM_MOUSEHWHEEL, WM_KEYDOWN, WM_SYSKEYDOWN, WM_POINTERDOWN,
    WM_POINTERWHEEL, WM_POINTERHWHEEL, WM_ENTERSIZEMOVE, WM_DPICHANGED,
    WM_SYSCOMMAND, WM_WINDOWPOSCHANGING, WM_SIZE, WM_SETTINGCHANGE,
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

fn client_size(hwnd: HWND) -> Option<[u32; 2]> {
    let mut client = RECT::default();
    unsafe { GetClientRect(hwnd, &mut client) }.ok()?;
    let width = client.right - client.left;
    let height = client.bottom - client.top;
    (width > 0 && height > 0).then_some([width as u32, height as u32])
}

fn mouse_move_is_drag(wparam: WPARAM) -> bool {
    let buttons = MK_LBUTTON | MK_RBUTTON | MK_MBUTTON | MK_XBUTTON1 | MK_XBUTTON2;
    wparam.0 & buttons.0 as usize != 0
}

#[derive(Clone, Copy)]
struct VisualMotion { hwnd: HWND, client: [u32; 2], started: Instant }
thread_local! {
    static VISUAL_MOTION: Cell<Option<VisualMotion>> = const { Cell::new(None) };
}

pub(crate) fn start(hwnd: HWND) -> bool {
    if !supports(hwnd) || !system_animation_enabled() || independent_surface_visible(hwnd) { return false; }
    let Some(client) = client_size(hwnd) else { return false; };
    if !eframe::wgpu::hal::dx12::animate_opening_for_window(hwnd.0 as isize, client) { return false; }
    VISUAL_MOTION.set(Some(VisualMotion { hwnd, client, started: Instant::now() }));
    true
}

fn finish_visual(hwnd: HWND) {
    if VISUAL_MOTION.get().is_some_and(|motion| motion.hwnd == hwnd) { VISUAL_MOTION.set(None); }
    eframe::wgpu::hal::dx12::finish_opening_for_window(hwnd.0 as isize);
}

// Hit testing remains at final Win32 geometry. End the decorative scale
// before forwarding an intentional input or resizing a moving root. Moving
// the pointer over a window (without a mouse button) must not cut the effect.
// Do not cancel a still-cloaked GPU readiness gate.
pub(crate) fn observe_visual_input(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) {
    let Some(motion) = VISUAL_MOTION.get().filter(|motion| motion.hwnd == hwnd) else { return; };
    if !eframe::wgpu::hal::dx12::opening_animation_active(hwnd.0 as isize) {
        VISUAL_MOTION.set(None);
        return;
    }
    let cancel = match msg {
        // WM_MOUSEMOVE carries the actual MK_* button state. Non-client
        // hover carries a hit-test code, not button flags; actual NC presses
        // and move/resize entry are handled separately below.
        WM_MOUSEMOVE => mouse_move_is_drag(wparam),
        WM_NCMOUSEMOVE => false,
        WM_LBUTTONDOWN | WM_RBUTTONDOWN | WM_MBUTTONDOWN | WM_XBUTTONDOWN |
        WM_LBUTTONDBLCLK | WM_RBUTTONDBLCLK | WM_MBUTTONDBLCLK | WM_XBUTTONDBLCLK |
        WM_NCLBUTTONDOWN | WM_NCRBUTTONDOWN | WM_NCMBUTTONDOWN | WM_NCXBUTTONDOWN |
        WM_NCLBUTTONDBLCLK | WM_NCRBUTTONDBLCLK | WM_NCMBUTTONDBLCLK | WM_NCXBUTTONDBLCLK |
        WM_MOUSEWHEEL | WM_MOUSEHWHEEL | WM_KEYDOWN | WM_SYSKEYDOWN |
        WM_POINTERDOWN | WM_POINTERWHEEL | WM_POINTERHWHEEL |
        WM_ENTERSIZEMOVE | WM_DPICHANGED | WM_SYSCOMMAND => true,
        WM_SIZE => client_size(hwnd) != Some(motion.client),
        WM_SETTINGCHANGE => !system_animation_enabled(),
        WM_WINDOWPOSCHANGING if lparam.0 != 0 => {
            let proposed = unsafe { &*(lparam.0 as *const WINDOWPOS) };
            if proposed.flags.contains(SWP_NOSIZE) { false } else {
                let mut current = RECT::default();
                unsafe { GetWindowRect(hwnd, &mut current) }.is_err()
                    || (proposed.cx != current.right - current.left || proposed.cy != current.bottom - current.top)
            }
        }
        _ => false,
    };
    if cancel {
        let age = motion.started.elapsed().as_millis();
        finish_visual(hwnd);
        log::info!("[OPENING] visual motion input cancelled hwnd={} msg=0x{:X} age_ms={age}",
            hwnd.0 as isize, msg);
    }
}

pub(crate) fn active(hwnd: HWND) -> bool {
    RESIDENT.with(|state| state.borrow().pending.as_ref().is_some_and(|p| p.target.hwnd == hwnd))
        || eframe::wgpu::hal::dx12::opening_animation_active(hwnd.0 as isize)
}

pub(crate) fn finish(hwnd: HWND) {
    if let Some(pending) = take_pending(hwnd) { release_cloak(&pending); }
    finish_visual(hwnd);
}

/// Posted by the native completion waiter, processed by the exact root HWND.
/// The generation and internal completion state must both match.
pub(crate) const READY_MESSAGE: u32 = WM_APP + 0x3A5;
pub(crate) const MAX_REVEAL_WAIT: Duration = Duration::from_millis(550);
pub(crate) const TIMEOUT_TIMER_ID: usize = 0x4D54543A;
const COMPLETE: u8 = 1;
const FAILED: u8 = 2;
const CANCELLED: u8 = 3;

#[derive(Clone, Copy)]
struct HiddenTarget { hwnd: HWND, expect_maximized: bool, retained: Option<RetainedTarget>, hidden_at: Instant, retained_invalidated: bool }

const RETAINED_WARM_LIMIT: Duration = Duration::from_secs(5);

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
struct RetainedTarget {
    serial: u64,
    size: [u32; 2],
    dpi: u32,
    maximized: bool,
    trim_count: u64,
}

impl RetainedTarget {
    fn current(hwnd: HWND) -> Option<Self> {
        let serial = eframe::egui_wgpu::winit::last_root_present_serial();
        let size = client_size(hwnd)?;
        let dpi = unsafe { GetDpiForWindow(hwnd) };
        if serial == 0 || dpi == 0 || unsafe { IsIconic(hwnd).as_bool() }
            || eframe::egui_wgpu::winit::last_normal_root_present_serial() != serial
            || eframe::egui_wgpu::winit::last_root_present_size() != Some(size) {
            return None;
        }
        Some(Self { serial, size, dpi, maximized: unsafe { IsZoomed(hwnd).as_bool() },
            trim_count: crate::app::state::working_set_trim_api_count() })
    }
    fn rejection(self, current: Option<Self>, serial: u64) -> Option<&'static str> {
        if self.serial != serial { return Some("hidden_present_serial_changed"); }
        let Some(current) = current else { return Some("current_present_unavailable"); };
        if self.serial != current.serial { Some("hidden_present_serial_changed") }
        else if self.size != current.size { Some("hidden_size_changed") }
        else if self.dpi != current.dpi { Some("hidden_dpi_changed") }
        else if self.maximized != current.maximized { Some("hidden_maximized_changed") }
        else if self.trim_count != current.trim_count { Some("hidden_working_set_trimmed") }
        else { None }
    }

    fn matches(self, current: Option<Self>, serial: u64, size: [u32; 2]) -> bool {
        self.serial == serial && self.size == size && Some(self) == current
    }
}

#[derive(Clone)]
struct Submitted {
    serial: u64,
    size: [u32; 2],
    status: Arc<AtomicU8>,
}

#[derive(Clone)]
struct Pending {
    target: HiddenTarget,
    generation: usize,
    since: Instant,
    after_serial: Option<u64>,
    submitted: Option<Submitted>,
    previous_foreground: HWND,
    last_input: Option<u32>,
}

impl Pending {
    fn fresh(&self, serial: u64) -> bool {
        self.after_serial.is_some_and(|baseline| serial > baseline)
    }
    fn accepts_ready(&self, hwnd: HWND, generation: usize) -> bool {
        self.target.hwnd == hwnd && self.generation == generation
            && self.submitted.as_ref().is_some_and(|frame| matches!(frame.status.load(Ordering::Acquire), COMPLETE | FAILED))
    }
    fn expired(&self, now: Instant) -> bool {
        now.saturating_duration_since(self.since) >= MAX_REVEAL_WAIT
    }
}

#[derive(Default)]
struct ResidentOpening {
    target: Option<HiddenTarget>,
    pending: Option<Pending>,
    uncloak_retry: Option<HWND>,
    generation: usize,
}

thread_local! { static RESIDENT: RefCell<ResidentOpening> = RefCell::new(ResidentOpening::default()); }
// DwmFlush has no timeout argument. Only one waiter can exist per process;
// the HWND's native deadline is independent, and the waiter drops the native
// fence objects before entering DwmFlush. A stalled waiter cannot accumulate
// threads or keep a later opening cloaked.
static WORKER_BUSY: AtomicBool = AtomicBool::new(false);

fn last_input_tick() -> Option<u32> {
    let mut last = LASTINPUTINFO { cbSize: std::mem::size_of::<LASTINPUTINFO>() as u32, dwTime: 0 };
    unsafe { GetLastInputInfo(&mut last).as_bool() }.then_some(last.dwTime)
}

/// Only the owning application's actual hide path can mark an eligible root.
/// A login-hidden startup may not have created its DComp surface yet; check
/// its registered visual again at the user's actual open request.
pub(crate) fn remember_hidden(hwnd: HWND, eligible: bool, expect_maximized: bool, warm: bool) {
    let retained = (eligible && warm && supports(hwnd))
        .then(|| RetainedTarget::current(hwnd)).flatten();
    // Cold login hides never claim an already presented frame. The explicit
    // native visibility hold belongs only to the owning root.
    eframe::egui_wgpu::winit::set_root_resident_hidden_paint_hold(
        eligible && warm && super::resident_autostart::initial_visibility_held(hwnd)
    );
    if warm {
        log::info!("[OPENING] resident hidden frame captured={retained:?}");
    }
    RESIDENT.with(|state| state.borrow_mut().target = eligible.then_some(HiddenTarget { hwnd, expect_maximized, retained, hidden_at: Instant::now(), retained_invalidated:false }));
}

pub(crate) fn on_hidden_probe_present(serial:u64,size:[u32;2],composed_at_submit:bool) {
    let target=RESIDENT.with(|state| state.borrow().target);
    let Some(target)=target else {return;};
    if unsafe {IsWindowVisible(target.hwnd).as_bool()} || !super::resident_autostart::initial_visibility_held(target.hwnd) {return;}
    let current=RetainedTarget::current(target.hwnd).filter(|r|r.serial==serial&&r.size==size && !target.retained_invalidated);
    RESIDENT.with(|state| {
        let mut state=state.borrow_mut();
        if let Some(hidden)=state.target.as_mut().filter(|h|h.hwnd==target.hwnd) {
            hidden.retained=current;
            hidden.hidden_at=Instant::now();
        }
    });
    log::info!("[OPENING] resident hidden probe present valid={} composed_at_submit={} width={} height={}",current.is_some(),composed_at_submit,size[0],size[1]);
}

pub(crate) fn note_hidden_probe_content_change(hwnd: HWND) {
    let was_valid=RESIDENT.with(|state|state.borrow().target.is_some_and(|h|h.hwnd==hwnd && !h.retained_invalidated));
    if was_valid {
        invalidate_retained_target(hwnd);
        log::info!("[OPENING] resident hidden probe invalidated known_content_change");
    }
}

pub(crate) fn invalidate_dirty_retained_content(hwnd: HWND) {
    // This is separate from the ordinary readiness gate. A known change
    // that hasn't reached the visible listing yet cannot use old pixels.
    let had_retained = RESIDENT.with(|state| {
        let state = state.borrow();
        state.pending.as_ref().is_some_and(|p| p.target.hwnd == hwnd && p.target.retained.is_some())
    });
    if had_retained {
        invalidate_retained_target(hwnd);
        eframe::egui_wgpu::winit::set_root_reuse_hook(None);
        log::info!("[OPENING] resident retained fallback reason=known_pending_content_change");
    }
}

pub(crate) fn retained_content_pending(hwnd: HWND) -> bool {
    RESIDENT.with(|state| state.borrow().pending.as_ref().is_some_and(|p|
        p.target.hwnd == hwnd && p.target.retained.is_some() && p.submitted.is_none()))
}

pub(crate) fn invalidate_retained_target(hwnd: HWND) {
    RESIDENT.with(|state| {
        let mut state = state.borrow_mut();
        if let Some(target) = state.target.as_mut().filter(|target| target.hwnd == hwnd) {
            target.retained = None;
            target.retained_invalidated = true;
        }
        if let Some(pending) = state.pending.as_mut().filter(|p| p.target.hwnd == hwnd) {
            pending.target.retained = None;
            pending.target.retained_invalidated = true;
        }
    });
}

/// Keep the existing native shown/maximized state so the renderer may paint,
/// but do not expose a newly remapped black swapchain. This is a readiness
/// gate even with system motion disabled, not an animation delay. Reuse the
/// same DWM cloak as cold startup, only for this eligible hidden root.
pub(crate) fn prepare_resident(hwnd: HWND) {
    let target = RESIDENT.with(|state| {
        let state = state.borrow();
        if state.pending.is_some() { return Err("pending"); }
        if state.uncloak_retry.is_some() { return Err("uncloak_retry"); }
        state.target.filter(|target| target.hwnd == hwnd).ok_or("no_hidden_target")
    });
    let target = match target {
        Ok(target) => target,
        Err(reason) => {
            log::info!("[OPENING] resident prepare skipped reason={reason}");
            return;
        }
    };
    let reason = if WORKER_BUSY.load(Ordering::Acquire) { Some("worker_busy") }
        else if unsafe { IsWindowVisible(hwnd).as_bool() } { Some("already_visible") }
        else if unsafe { IsIconic(hwnd).as_bool() } { Some("iconic") }
        else if !supports(hwnd) { Some("unsupported_visual") }
        else if independent_surface_visible(hwnd) { Some("independent_surface") }
        else { None };
    if let Some(reason) = reason {
        log::info!("[OPENING] resident prepare skipped reason={reason}");
        return;
    }
    let since = Instant::now();
    let previous_foreground = unsafe { GetForegroundWindow() };
    let last_input = last_input_tick();
    if !super::window_cloak::set_window_cloaked(hwnd, true) {
        log::info!("[OPENING] resident prepare skipped reason=cloak_failed");
        return;
    }
    RESIDENT.with(|state| {
        let mut state = state.borrow_mut();
        state.generation = state.generation.wrapping_add(1).max(1);
        state.pending = Some(Pending { target, generation: state.generation, since, after_serial: None,
            submitted: None, previous_foreground, last_input });
    });
    // Fail open on timer failure, before the ordinary native ShowWindow.
    if unsafe { SetTimer(Some(hwnd), TIMEOUT_TIMER_ID, MAX_REVEAL_WAIT.as_millis() as u32, None) } == 0 {
        finish(hwnd);
        log::info!("[OPENING] resident prepare skipped reason=timer_failed");
        return;
    }
    log::info!("[OPENING] resident ready gate cloaked");
}

/// Called after the actual existing Open action (including any saved maximize
/// command) is consumed. Force one normal, final-size, post-arm root Present.
pub(crate) fn arm_resident(hwnd: HWND) -> bool {
    let armed = RESIDENT.with(|state| {
        let mut state = state.borrow_mut();
        let Some(pending) = state.pending.as_mut().filter(|p| p.target.hwnd == hwnd) else { return false; };
        if pending.after_serial.is_some() { return false; }
        pending.after_serial = Some(eframe::egui_wgpu::winit::last_root_present_serial());
        true
    });
    if armed {
        eframe::egui_wgpu::winit::set_root_present_hook(Some(on_root_present));
        let rejection = RESIDENT.with(|state| {
            let state = state.borrow();
            let Some(p) = state.pending.as_ref() else { return Some("no_pending"); };
            if p.target.hidden_at.elapsed() > RETAINED_WARM_LIMIT { return Some("hidden_expired"); }
            let Some(old) = p.target.retained else { return Some("hidden_capture_unavailable_or_invalidated"); };
            let current = RetainedTarget::current(hwnd);
            let reason = old.rejection(current, eframe::egui_wgpu::winit::last_root_present_serial());
            if reason.is_some() {
                log::info!("[OPENING] resident retained hidden={old:?} current={current:?}");
            }
            reason
        });
        if let Some(reason) = rejection {
            log::info!("[OPENING] resident retained fallback reason={reason}");
        } else {
            eframe::egui_wgpu::winit::set_root_reuse_hook(Some(on_root_reuse));
        }
        eframe::egui_wgpu::winit::invalidate_presented_frames();
    }
    armed
}

// This hook is issued only after a normal root UI pass matches the existing
// pixels and DXGI verifies the same surface has a completed display receipt.
fn on_root_reuse(serial: u64, size: [u32; 2], receipt: &'static str) {
    if receipt != "composed" {
        log::info!("[OPENING] resident retained fallback reason={receipt}");
        return;
    }
    let pending = RESIDENT.with(|state| state.borrow().pending.clone());
    let Some(pending) = pending.filter(|p| p.submitted.is_none() && !p.expired(Instant::now())) else { return; };
    let hwnd = pending.target.hwnd;
    let Some(retained) = pending.target.retained else { return; };
    if pending.target.hidden_at.elapsed() > RETAINED_WARM_LIMIT || pending.after_serial != Some(serial) || !retained.matches(RetainedTarget::current(hwnd), serial, size)
        || !at_final_client(pending.target, size) || independent_surface_visible(hwnd) {
        return;
    }
    // If motion was requested but cannot be committed, preserve the ordinary
    // C250 gate, not an accidental snap at the end of the old close.
    let wants_motion = system_animation_enabled();
    let started = wants_motion && start(hwnd);
    if wants_motion && !started { return; }
    let Some(pending) = take_pending(hwnd) else { return; };
    let released = release_cloak(&pending);
    if !released { finish_visual(hwnd); }
    log::info!("[OPENING] resident compositor_motion={} completed=true uncloak={released} ready_ms={} effect_ms={} retained=true",
        started && released, pending.since.elapsed().as_millis(),
        if started && released { eframe::wgpu::hal::dx12::OPENING_ANIMATION_MILLISECONDS } else { 0 });
}

fn at_final_client(target: HiddenTarget, presented: [u32; 2]) -> bool {
    (unsafe {
        IsWindowVisible(target.hwnd).as_bool()
            && !IsIconic(target.hwnd).as_bool()
            && (!target.expect_maximized || IsZoomed(target.hwnd).as_bool())
    }) && client_size(target.hwnd) == Some(presented)
}

fn publish_completion(hwnd: isize, generation: usize, status: &AtomicU8, result: u8) {
    if status.compare_exchange(0, result, Ordering::AcqRel, Ordering::Acquire).is_err() { return; }
    // Cancelled or destroyed roots must not receive a late cross-process
    // HWND notification. The receiver also checks its private generation.
    let hwnd = HWND(hwnd as *mut _);
    let mut pid = 0;
    unsafe { GetWindowThreadProcessId(hwnd, Some(&mut pid)); }
    if pid == std::process::id() && status.load(Ordering::Acquire) == result {
        unsafe { let _ = PostMessageW(Some(hwnd), READY_MESSAGE, WPARAM(generation), LPARAM(0)); }
    }
}

fn on_root_present(serial: u64, size: [u32; 2], device: &eframe::wgpu::Device, queue: &eframe::wgpu::Queue) {
    let pending = RESIDENT.with(|state| state.borrow().pending.clone());
    let Some(pending) = pending.filter(|p| p.submitted.is_none() && p.fresh(serial) && !p.expired(Instant::now())) else { return; };
    if !at_final_client(pending.target, size) { return; }
    // Once the exact current-size frame is submitted, signal the same DX12
    // graphics and presentation queues while the HAL handles are live. Their
    // guards are dropped before the worker, which waits only native fences.
    let status = Arc::new(AtomicU8::new(0));
    RESIDENT.with(|state| {
        if let Some(p) = state.borrow_mut().pending.as_mut().filter(|p| p.generation == pending.generation) {
            p.submitted = Some(Submitted { serial, size, status: Arc::clone(&status) });
        }
    });
    eframe::egui_wgpu::winit::set_root_present_hook(None);
    let hwnd = pending.target.hwnd.0 as isize;
    let generation = pending.generation;
    if WORKER_BUSY.compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire).is_err() {
        publish_completion(hwnd, generation, &status, FAILED);
        return;
    }
    let fences = (|| {
        use eframe::wgpu::hal::{api::Dx12, dx12::OpeningFences};
        // These are the exact matching device and queue passed by the normal
        // root renderer immediately after its own Present. The additional
        // queue Signals only order completion; they mutate no GPU resources.
        let device = unsafe { device.as_hal::<Dx12>() }?;
        let queue = unsafe { queue.as_hal::<Dx12>() }?;
        unsafe { OpeningFences::signal(&device, &queue) }
    })();
    let Some(fences) = fences else {
        WORKER_BUSY.store(false, Ordering::Release);
        publish_completion(hwnd, generation, &status, FAILED);
        return;
    };
    let since = pending.since;
    // Keep the owning wgpu device alive while its native fences are pending;
    // neither the worker nor its waits acquire wgpu polling/submission locks.
    let device_lifetime = (*device).clone();
    let worker_status = Arc::clone(&status);
    let worker = std::thread::Builder::new().name("resident-open-ready".into()).spawn(move || {
        struct ReleaseWorker;
        impl Drop for ReleaseWorker {
            fn drop(&mut self) { WORKER_BUSY.store(false, Ordering::Release); }
        }
        let release = ReleaseWorker;
        let gpu_start = Instant::now();
        let gpu_ready = MAX_REVEAL_WAIT.checked_sub(since.elapsed()).is_some_and(|remaining| fences.wait(remaining));
        drop(fences);
        drop(device_lifetime);
        let gpu_ms = gpu_start.elapsed().as_millis();
        // Never call a blocking DWM or GPU wait from the UI thread. Flush
        // queued application DirectX surface work after both fences finish;
        // the native HWND timer can release even if DWM stalls here.
        let dwm_start = Instant::now();
        let ready = gpu_ready && worker_status.load(Ordering::Acquire) == 0
            && since.elapsed() < MAX_REVEAL_WAIT && unsafe { DwmFlush().is_ok() };
        log::info!("[OPENING] resident completion gpu_ready={gpu_ready} dwm_ready={ready} gpu_ms={gpu_ms} dwm_ms={} elapsed_ms={}",
            dwm_start.elapsed().as_millis(), since.elapsed().as_millis());
        // No native worker resources or waits remain. Make this slot
        // available before notifying the HWND that it may reveal again.
        drop(release);
        publish_completion(hwnd, generation, &worker_status, if ready { COMPLETE } else { FAILED });
    });
    if worker.is_err() {
        WORKER_BUSY.store(false, Ordering::Release);
        publish_completion(hwnd, generation, &status, FAILED);
    }
}

pub(crate) fn handle_ready(hwnd: HWND, generation: usize) {
    let pending = RESIDENT.with(|state| state.borrow().pending.clone());
    let Some(pending) = pending.filter(|p| p.accepts_ready(hwnd, generation)) else { return; };
    let submitted = pending.submitted.as_ref().unwrap();
    let ready = submitted.status.load(Ordering::Acquire) == COMPLETE
        && !pending.expired(Instant::now()) && pending.fresh(submitted.serial)
        && at_final_client(pending.target, submitted.size)
        && eframe::egui_wgpu::winit::last_root_present_size() == Some(submitted.size);
    let Some(pending) = take_pending(hwnd) else { return; };
    // Same as the existing cold reveal: only animate an already-ready root,
    // and only if system motion and the independent-surface guards allow it.
    let started = ready && start(hwnd);
    let released = release_cloak(&pending);
    if !released { finish_visual(hwnd); }
    log::info!("[OPENING] resident compositor_motion={} completed={ready} uncloak={released} ready_ms={} effect_ms={}",
        started && released, pending.since.elapsed().as_millis(),
        if started && released { eframe::wgpu::hal::dx12::OPENING_ANIMATION_MILLISECONDS } else { 0 });
}

fn take_pending(hwnd: HWND) -> Option<Pending> {
    let pending = RESIDENT.with(|state| {
        let mut state = state.borrow_mut();
        if state.pending.as_ref().is_some_and(|p| p.target.hwnd == hwnd) { state.pending.take() } else { None }
    });
    if let Some(pending) = &pending {
        if let Some(frame) = &pending.submitted { frame.status.store(CANCELLED, Ordering::Release); }
        eframe::egui_wgpu::winit::set_root_present_hook(None);
        eframe::egui_wgpu::winit::set_root_reuse_hook(None);
        unsafe { let _ = KillTimer(Some(hwnd), TIMEOUT_TIMER_ID); }
    }
    pending
}

fn release_cloak(pending: &Pending) -> bool {
    let hwnd = pending.target.hwnd;
    let released = super::window_cloak::set_window_cloaked(hwnd, false);
    if !released {
        log::warn!("[OPENING] resident uncloak failed; retry on native coordinator");
        RESIDENT.with(|state| state.borrow_mut().uncloak_retry = Some(hwnd));
    } else if unsafe { IsWindowVisible(hwnd).as_bool() && GetForegroundWindow() == pending.previous_foreground }
        && pending.last_input.is_some() && pending.last_input == last_input_tick()
    {
        // Preserve the original explicit restore if DWM temporarily refused
        // native foreground while cloaked. Do not steal a new user's focus.
        unsafe { let _ = SetForegroundWindow(hwnd); }
    }
    released
}

/// Native one-shot timer + existing UI/coordinator tick fail open, even if a
/// GPU submission or DWM flush never returns. A later open cannot use a stale
/// waiter, and a release failure is retried on the existing coordinator.
pub(crate) fn expire(hwnd: HWND) {
    let retry = RESIDENT.with(|state| state.borrow().uncloak_retry == Some(hwnd));
    if retry && super::window_cloak::set_window_cloaked(hwnd, false) {
        RESIDENT.with(|state| state.borrow_mut().uncloak_retry = None);
    }
    let timed_out = RESIDENT.with(|state| state.borrow().pending.as_ref().is_some_and(|p| p.target.hwnd == hwnd && p.expired(Instant::now())));
    if timed_out {
        finish(hwnd);
        log::warn!("[OPENING] resident ready gate deadline; failed open");
    }
}

pub(crate) fn handle_timeout(hwnd: HWND) {
    let has_pending = RESIDENT.with(|state| state.borrow().pending.as_ref().is_some_and(|p| p.target.hwnd == hwnd));
    if !has_pending {
        unsafe { let _ = KillTimer(Some(hwnd), TIMEOUT_TIMER_ID); }
    } else {
        // A stale posted WM_TIMER from rapid close/reopen cannot end the new
        // generation until its own age has actually reached the deadline.
        expire(hwnd);
    }
}

pub(crate) fn forget(hwnd: HWND) {
    finish(hwnd);
    RESIDENT.with(|state| {
        let mut state = state.borrow_mut();
        if state.target.is_some_and(|target| target.hwnd == hwnd) { state.target = None; }
        if state.uncloak_retry == Some(hwnd) { state.uncloak_retry = None; }
    });
    eframe::egui_wgpu::winit::set_root_present_hook(None);
    eframe::egui_wgpu::winit::set_root_reuse_hook(None);
    eframe::egui_wgpu::winit::set_root_resident_hidden_paint_hold(false);
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_a_held_mouse_button_makes_client_motion_an_intentional_drag() {
        use windows::Win32::System::SystemServices::{MK_CONTROL, MK_SHIFT};
        assert!(!mouse_move_is_drag(WPARAM(0)));
        assert!(!mouse_move_is_drag(WPARAM((MK_CONTROL | MK_SHIFT).0 as usize)));
        for button in [MK_LBUTTON, MK_RBUTTON, MK_MBUTTON, MK_XBUTTON1, MK_XBUTTON2] {
            assert!(mouse_move_is_drag(WPARAM(button.0 as usize)));
            assert!(mouse_move_is_drag(WPARAM((button | MK_SHIFT).0 as usize)));
        }
    }
    #[test]
    fn resident_open_does_not_accept_the_old_frame_or_a_frame_before_arming() {
        let mut p = Pending { target: HiddenTarget { hwnd: HWND::default(), expect_maximized: false, retained: None, hidden_at: Instant::now(), retained_invalidated:false },
            generation: 3, since: Instant::now(), after_serial: None, submitted: None, previous_foreground: HWND::default(), last_input: None };
        assert!(!p.fresh(8));
        p.after_serial = Some(8);
        assert!(!p.fresh(7));
        assert!(!p.fresh(8));
        assert!(p.fresh(9));
    }
    #[test]
    fn retained_frame_requires_exact_geometry_dpi_present_and_no_trim() {
        let ready = RetainedTarget { serial: 7, size: [800, 600], dpi: 96, maximized: false, trim_count: 3 };
        assert!(ready.matches(Some(ready), 7, [800, 600]));
        assert_eq!(ready.rejection(Some(ready), 7), None);
        assert_eq!(ready.rejection(Some(ready), 8), Some("hidden_present_serial_changed"));
        assert_eq!(ready.rejection(None, 7), Some("current_present_unavailable"));
        assert_eq!(ready.rejection(Some(RetainedTarget { trim_count: 4, ..ready }), 7), Some("hidden_working_set_trimmed"));
        assert!(!ready.matches(None, 7, [800, 600]));
        assert!(!ready.matches(Some(ready), 8, [800, 600]));
        assert!(!ready.matches(Some(ready), 7, [801, 600]));
        for dirty in [
            RetainedTarget { serial: 8, ..ready },
            RetainedTarget { size: [801, 600], ..ready },
            RetainedTarget { dpi: 144, ..ready },
            RetainedTarget { maximized: true, ..ready },
            RetainedTarget { trim_count: 4, ..ready },
        ] {
            assert!(!ready.matches(Some(dirty), 7, [800, 600]));
        }
    }
    #[test]
    fn stale_generation_or_timer_cannot_complete_the_next_open() {
        let hwnd = HWND(1 as *mut _);
        let now = Instant::now();
        let mut p = Pending { target: HiddenTarget { hwnd, expect_maximized: false, retained: None, hidden_at: now, retained_invalidated:false },
            generation: 9, since: now, after_serial: Some(3), submitted: None, previous_foreground: HWND::default(), last_input: None };
        assert!(!p.accepts_ready(hwnd, 9));
        let status = Arc::new(AtomicU8::new(0));
        p.submitted = Some(Submitted { serial: 4, size: [800,600], status: Arc::clone(&status) });
        assert!(!p.accepts_ready(hwnd, 9));
        status.store(CANCELLED, Ordering::Release);
        assert!(!p.accepts_ready(hwnd, 9));
        status.store(COMPLETE, Ordering::Release);
        assert!(!p.accepts_ready(hwnd, 8));
        assert!(!p.accepts_ready(HWND(2 as *mut _), 9));
        assert!(p.accepts_ready(hwnd, 9));
        assert!(!p.expired(now + MAX_REVEAL_WAIT - Duration::from_millis(1)));
        assert!(p.expired(now + MAX_REVEAL_WAIT));
    }
}
