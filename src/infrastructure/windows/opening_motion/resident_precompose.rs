//! Opt-in diagnostic only: preserve a genuinely composed root behind its
//! owning application's DWM cloak, without making it logically visible.
use super::{client_size, independent_surface_visible, supports};
use std::{cell::RefCell, time::{Duration, Instant}};
use windows::core::w;
use windows::Win32::Foundation::{HANDLE, HWND, LPARAM, RECT, WPARAM};
use windows::Win32::Graphics::Dwm::{DwmGetWindowAttribute, DWMWA_CLOAKED};
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::WindowsAndMessaging::{
    GetForegroundWindow, GetPropW, GetWindowRect, GetWindowThreadProcessId, IsIconic,
    IsWindowVisible, IsZoomed, RemovePropW, SetPropW, ShowWindow, SW_HIDE, SW_SHOWNOACTIVATE,
    WM_ACTIVATE, WM_SETFOCUS, WM_MOUSEACTIVATE, WM_LBUTTONDOWN, WM_RBUTTONDOWN,
    WM_MBUTTONDOWN, WM_XBUTTONDOWN, WM_MOUSEWHEEL, WM_MOUSEHWHEEL, WM_KEYDOWN, WM_SYSKEYDOWN,
    WM_NCLBUTTONDOWN, WM_NCRBUTTONDOWN, WM_NCMBUTTONDOWN, WM_NCXBUTTONDOWN,
    WM_DPICHANGED, WM_DISPLAYCHANGE, WM_SETTINGCHANGE, WM_THEMECHANGED, WM_DWMCOMPOSITIONCHANGED,
};
use crate::infrastructure::windows::{resident_autostart, window_cloak};

const CLOAK_APP: u32 = 1;
const SETTLE: Duration = Duration::from_millis(550);
const FRESH: Duration = Duration::from_secs(2);
const MARKER: windows::core::PCWSTR = w!("MTT.FileManager.DiagnosticOwnerCloak");

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Geometry { rect: [i32;4], client: [u32;2], dpi: u32, maximized: bool }
impl Geometry {
    fn current(hwnd: HWND) -> Option<Self> {
        let mut rect=RECT::default();
        unsafe { GetWindowRect(hwnd,&mut rect) }.ok()?;
        let dpi=unsafe { GetDpiForWindow(hwnd) };
        if dpi==0 { return None; }
        Some(Self { rect:[rect.left,rect.top,rect.right,rect.bottom], client:client_size(hwnd)?, dpi,
            maximized:unsafe { IsZoomed(hwnd).as_bool() } })
    }
}
#[derive(Clone, Copy, Debug)]
pub(super) struct WarmFrame { geometry: Geometry, serial:u64, at:Instant, listing:(u64,usize) }
impl WarmFrame {
    pub(super) fn matches_listing(self,listing:(u64,usize))->bool {self.listing==listing}
    pub(super) fn matches(self, hwnd:HWND, serial:u64, size:[u32;2]) -> bool {
        self.serial==serial && size==self.geometry.client && self.at.elapsed()<=FRESH
            && Geometry::current(hwnd)==Some(self.geometry)
            && eframe::egui_wgpu::winit::last_root_present_serial()==serial
            && eframe::egui_wgpu::winit::last_normal_root_present_serial()==serial
    }
}
#[derive(Clone, Copy, PartialEq, Eq)]
enum Phase { Waiting, Activating, Cloaked, Faulted }
#[derive(Clone, Copy)]
struct Target { hwnd:HWND, generation:u64, since:Instant, geometry:Geometry, listing:(u64,usize), phase:Phase, frame:Option<WarmFrame> }
#[derive(Default)]
struct State { generation:u64, target:Option<Target> }
thread_local! { static STATE:RefCell<State>=RefCell::new(State::default()); }

pub(crate) fn enabled() -> bool {
    std::env::var("MTT_RESIDENT_OWNER_CLOAK_DIAG").is_ok_and(|value|value=="1")
}
fn current(hwnd:HWND) -> Option<Target> {
    STATE.with(|state|state.borrow().target.filter(|target|target.hwnd==hwnd))
}
fn owned(hwnd:HWND) -> bool {
    let mut pid=0;
    unsafe { GetWindowThreadProcessId(hwnd,Some(&mut pid)); }
    pid==std::process::id()
}
fn cloak_mask(hwnd:HWND) -> Option<u32> {
    let mut mask=0u32;
    unsafe { DwmGetWindowAttribute(hwnd,DWMWA_CLOAKED,(&mut mask as *mut u32).cast(),std::mem::size_of::<u32>() as u32) }.ok()?;
    Some(mask)
}
/// Per-HWND property, also queried by background/coordination code on other threads.
pub(crate) fn marker(hwnd:HWND) -> bool {
    !hwnd.is_invalid() && !unsafe { GetPropW(hwnd,MARKER) }.is_invalid()
}
pub(crate) fn native_hidden_or_precomposed(hwnd:HWND) -> bool {
    !unsafe { IsWindowVisible(hwnd).as_bool() } || marker(hwnd)
}
pub(crate) fn has_target(hwnd:HWND) -> bool { current(hwnd).is_some() }
fn valid_native(target:Target, raw_visible:bool) -> bool {
    owned(target.hwnd) && !unsafe { IsIconic(target.hwnd).as_bool() }
        && unsafe { IsWindowVisible(target.hwnd).as_bool() }==raw_visible
        && Geometry::current(target.hwnd)==Some(target.geometry)
        && resident_autostart::initial_visibility_held(target.hwnd)
        && supports(target.hwnd) && !independent_surface_visible(target.hwnd)
}
fn set_marker(hwnd:HWND) -> bool {
    unsafe { SetPropW(hwnd,MARKER,Some(HANDLE(std::ptr::dangling_mut::<u8>().cast()))) }.is_ok()
}
fn remove_marker(hwnd:HWND) { unsafe { let _=RemovePropW(hwnd,MARKER); } }
fn stop_probe() { eframe::egui_wgpu::winit::set_resident_hidden_probe(None); }
fn clear_paint_hold() { eframe::egui_wgpu::winit::set_root_resident_hidden_paint_hold(false); }

/// Retain the exact ordinary SW_HIDE. Only an explicit, clean live X schedules
/// the delayed experiment. A login-hidden or reset-workspace root never does.
pub(crate) fn schedule(hwnd:HWND,listing:(u64,usize)) -> bool {
    if !enabled() || !owned(hwnd) || cloak_mask(hwnd)!=Some(0) || marker(hwnd)
        || unsafe { IsWindowVisible(hwnd).as_bool() || IsIconic(hwnd).as_bool() }
        || !resident_autostart::initial_visibility_held(hwnd) || !supports(hwnd)
        || independent_surface_visible(hwnd) { return false; }
    let Some(geometry)=Geometry::current(hwnd) else { return false; };
    STATE.with(|state| {
        let mut state=state.borrow_mut();
        state.generation=state.generation.wrapping_add(1).max(1);
        state.target=Some(Target{hwnd,generation:state.generation,since:Instant::now(),geometry,listing,phase:Phase::Waiting,frame:None});
    });
    eframe::egui_wgpu::winit::set_root_resident_hidden_paint_hold(true);
    log::info!("[OWNER-CLOAK] scheduled settle_ms={} hwnd={}",SETTLE.as_millis(),hwnd.0 as isize);
    true
}

/// Fail closed: native hide first, then remove only this experiment's cloak.
/// Keep the render hold until the next explicit open; a hidden empty frame
/// must not erase the last real root pixels during an abort.
pub(crate) fn abort(hwnd:HWND, reason:&str) {
    let Some(target)=current(hwnd) else { return; };
    STATE.with(|state|state.borrow_mut().target=None);
    stop_probe();
    if target.phase!=Phase::Waiting || marker(hwnd) {
        if !owned(hwnd) { return; }
        unsafe { let _=ShowWindow(hwnd,SW_HIDE); }
        let can_release= !unsafe {IsWindowVisible(hwnd).as_bool()}
            && (cloak_mask(hwnd).is_some_and(|mask|mask&CLOAK_APP==0)
                || (window_cloak::set_window_cloaked(hwnd,false)&&cloak_mask(hwnd).is_some_and(|mask|mask&CLOAK_APP==0)));
        if !can_release {
            STATE.with(|state|state.borrow_mut().target=Some(Target{phase:Phase::Faulted,frame:None,..target}));
            log::warn!("[OWNER-CLOAK] abort retry reason={reason}");
            return;
        }
        remove_marker(hwnd);
    }
    log::info!("[OWNER-CLOAK] aborted reason={reason} age_ms={}",target.since.elapsed().as_millis());
}

pub(crate) fn listing_unchanged(hwnd:HWND,listing:(u64,usize))->bool {current(hwnd).is_none_or(|t|t.listing==listing)}
pub(super) fn owner_cloaked(hwnd:HWND)->bool {cloak_mask(hwnd)==Some(CLOAK_APP)}
pub(crate) fn tick(hwnd:HWND, eligible:bool, ctx:&eframe::egui::Context) {
    let Some(target)=current(hwnd) else { return; };
    if !eligible || target.phase==Phase::Faulted {
        abort(hwnd,if eligible {"fault_retry"} else {"dirty_or_ineligible"});
        return;
    }
    match target.phase {
        Phase::Waiting => {
            if !valid_native(target,false) || cloak_mask(hwnd)!=Some(0) { abort(hwnd,"waiting_native_changed"); return; }
            if let Some(delay)=SETTLE.checked_sub(target.since.elapsed()) {
                ctx.request_repaint_after(delay.max(Duration::from_millis(16)));
                return;
            }
            // Mark before ShowWindow's synchronous WM_SHOWWINDOW. The marker
            // prevents owned surfaces/tray bookkeeping from treating it as an open.
            STATE.with(|state|if let Some(t)=state.borrow_mut().target.as_mut(){t.phase=Phase::Activating;});
            let before=unsafe {GetForegroundWindow()};
            if !set_marker(hwnd) || !window_cloak::set_window_cloaked(hwnd,true) || cloak_mask(hwnd)!=Some(CLOAK_APP) {
                abort(hwnd,"owner_cloak_rejected"); return;
            }
            unsafe { let _=ShowWindow(hwnd,SW_SHOWNOACTIVATE); }
            let same= current(hwnd).is_some_and(|t|t.generation==target.generation&&t.phase==Phase::Activating);
            if !same {return;}
            if !valid_native(target,true) || cloak_mask(hwnd)!=Some(CLOAK_APP)
                || unsafe {GetForegroundWindow()}!=before || before==hwnd {
                abort(hwnd,"show_or_focus_contract_failed");return;
            }
            STATE.with(|state|if let Some(t)=state.borrow_mut().target.as_mut(){t.phase=Phase::Cloaked;});
            crate::app::state::cancel_pending_working_set_trim_for_native_restore();
            eframe::egui_wgpu::winit::set_resident_hidden_probe(Some(on_hidden_present));
            log::info!("[OWNER-CLOAK] activated generation={} age_ms={} raw_visible=true cloak_app=true",target.generation,target.since.elapsed().as_millis());
        }
        Phase::Cloaked => {
            if !valid_native(target,true) || cloak_mask(hwnd)!=Some(CLOAK_APP)
                || unsafe {GetForegroundWindow()}==hwnd {
                abort(hwnd,"cloaked_native_or_focus_changed");return;
            }
        }
        Phase::Activating | Phase::Faulted => return,
    }
    if let Some(delay)=eframe::egui_wgpu::winit::resident_hidden_probe_repaint_after() {
        ctx.request_repaint_after(delay.max(Duration::from_millis(16)));
    }
}

fn on_hidden_present(serial:u64,size:[u32;2],composed_at_submit:bool) {
    let target=STATE.with(|state|state.borrow().target);
    let Some(target)=target.filter(|target|target.phase==Phase::Cloaked) else {return;};
    if !marker(target.hwnd) || !valid_native(target,true) || cloak_mask(target.hwnd)!=Some(CLOAK_APP) || size!=target.geometry.client {
        // Leave the native cloak in place while the renderer is borrowed.
        // The next UI logic pass performs the native hide/rollback.
        STATE.with(|state|if let Some(t)=state.borrow_mut().target.as_mut(){t.phase=Phase::Faulted;t.frame=None;});
        stop_probe();
        super::super::device_change::request_ui_repaint();
        return;
    }
    // A later exact DXGI display receipt is still required at reopen. Never
    // interpret a Present return or this preliminary boolean as proof alone.
    let frame=WarmFrame{geometry:target.geometry,serial,at:Instant::now(),listing:target.listing};
    STATE.with(|state|if let Some(t)=state.borrow_mut().target.as_mut(){t.frame=Some(frame);});
    log::info!("[OWNER-CLOAK] hidden present generation={} serial={} composed_at_submit={composed_at_submit} size={size:?}",target.generation,serial);
}

/// Ordinary open transfers the existing owner cloak directly to the normal
/// Pending gate. Waiting/invalid targets use the original raw-hidden path.
pub(super) fn take_for_open(hwnd:HWND) -> (bool,Option<WarmFrame>) {
    let candidate=current(hwnd);
    let Some(target)=candidate else {clear_paint_hold();return (false,None);};
    if target.phase==Phase::Cloaked && marker(hwnd) && valid_native(target,true)
        && cloak_mask(hwnd)==Some(CLOAK_APP) {
        STATE.with(|state|state.borrow_mut().target=None);
        remove_marker(hwnd);stop_probe();clear_paint_hold();
        let frame=target.frame.filter(|frame|frame.at.elapsed()<=FRESH);
        log::info!("[OWNER-CLOAK] transferred_to_normal_gate generation={} fresh_frame={}",target.generation,frame.is_some());
        return (true,frame);
    }
    abort(hwnd,"open_before_warm_or_invalid");
    clear_paint_hold();
    // If the native hide failed, retain the owner cloak inside the full gate,
    // never release an unverified visible frame as a supposed fast path.
    if marker(hwnd) && cloak_mask(hwnd)==Some(CLOAK_APP) {
        STATE.with(|state|state.borrow_mut().target=None);remove_marker(hwnd);stop_probe();
        return (true,None);
    }
    if marker(hwnd) {
        STATE.with(|state|state.borrow_mut().target=None);remove_marker(hwnd);stop_probe();
    }
    (false,None)
}
pub(super) fn discard_open(hwnd:HWND)->bool {
    unsafe {let _=ShowWindow(hwnd,SW_HIDE);}
    !unsafe {IsWindowVisible(hwnd).as_bool()}
        && (cloak_mask(hwnd).is_some_and(|mask|mask&CLOAK_APP==0)
            || (window_cloak::set_window_cloaked(hwnd,false)&&cloak_mask(hwnd).is_some_and(|mask|mask&CLOAK_APP==0)))
}
pub(crate) fn forget(hwnd:HWND) {
    if current(hwnd).is_some() {STATE.with(|state|state.borrow_mut().target=None);}
    stop_probe();clear_paint_hold();remove_marker(hwnd);
}
/// Native activation/input into the hidden root is a failed experiment, not
/// a reason to fake hit-testing or transfer user focus. Prevent it from
/// reaching the application's file operations and return to the safe path.
pub(crate) fn observe(hwnd:HWND,msg:u32,wparam:WPARAM,_lparam:LPARAM) -> Option<isize> {
    if !marker(hwnd) {return None;}
    let input=matches!(msg,WM_MOUSEACTIVATE|WM_LBUTTONDOWN|WM_RBUTTONDOWN|WM_MBUTTONDOWN|WM_XBUTTONDOWN|
        WM_MOUSEWHEEL|WM_MOUSEHWHEEL|WM_KEYDOWN|WM_SYSKEYDOWN|WM_NCLBUTTONDOWN|WM_NCRBUTTONDOWN|WM_NCMBUTTONDOWN|WM_NCXBUTTONDOWN);
    if input || msg==WM_SETFOCUS || (msg==WM_ACTIVATE && wparam.0&0xffff!=0) {
        log::warn!("[OWNER-CLOAK] unexpected root activation_or_input msg=0x{msg:X}");
        abort(hwnd,"unexpected_root_activation_or_input");
        if input {return Some(if msg==WM_MOUSEACTIVATE {4}else{0});}
    } else if matches!(msg,WM_DPICHANGED|WM_DISPLAYCHANGE|WM_SETTINGCHANGE|WM_THEMECHANGED|WM_DWMCOMPOSITIONCHANGED) {
        abort(hwnd,"native_dpi_or_theme_changed");
    }
    None
}
