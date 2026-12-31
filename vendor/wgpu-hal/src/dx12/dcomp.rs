use alloc::{collections::BTreeMap, sync::{Arc, Weak}};
use core::{cell::RefCell, ffi, ptr};
use std::time::{Duration, Instant};

use once_cell::sync::Lazy;
use windows::{
    core::Interface as _,
    Win32::{Foundation::HWND, Graphics::DirectComposition},
};

use super::DynLib;

// Lazy-loaded DirectComposition library
#[derive(Debug)]
pub(crate) struct DCompLib {
    lib: Lazy<Result<DynLib, crate::SurfaceError>>,
}

impl DCompLib {
    pub(crate) fn new() -> Self {
        Self {
            lib: Lazy::new(|| unsafe {
                DynLib::new("dcomp.dll").map_err(|err| {
                    log::error!("Error loading dcomp.dll: {err}");
                    crate::SurfaceError::Other("Error loading dcomp.dll")
                })
            }),
        }
    }

    fn get_lib(&self) -> Result<&DynLib, crate::SurfaceError> {
        match self.lib.as_ref() {
            Ok(lib) => Ok(lib),
            Err(err) => Err(err.clone()),
        }
    }

    pub(crate) fn create_device(
        &self,
    ) -> Result<DirectComposition::IDCompositionDevice, crate::SurfaceError> {
        let lib = self.get_lib()?;

        // Calls windows::Win32::Graphics::DirectComposition::DCompositionCreateDevice2 on dcomp.dll
        type Fun = extern "system" fn(
            pdxdevice: *mut ffi::c_void,
            riid: *const windows_core::GUID,
            ppdcompdevice: *mut *mut ffi::c_void,
        ) -> windows_core::HRESULT;
        let func: libloading::Symbol<Fun> =
            unsafe { lib.get(c"DCompositionCreateDevice2".to_bytes()) }?;

        let mut res: Option<DirectComposition::IDCompositionDevice> = None;

        (func)(
            ptr::null_mut(),
            &DirectComposition::IDCompositionDevice::IID,
            <*mut _>::cast(&mut res),
        )
        .map(|| res.unwrap())
        .map_err(|err| {
            log::error!("DirectComposition::DCompositionCreateDevice2 failed: {err}");
            crate::SurfaceError::Other("DirectComposition::DCompositionCreateDevice2")
        })
    }
}

#[derive(Default)]
pub struct DCompState {
    inner: Option<Arc<InnerState>>,
}

impl DCompState {
    /// This will create a DirectComposition device and a target for the window handle if not already initialized.
    /// If the device is already initialized, it will return the existing state.
    pub unsafe fn get_or_init(
        &mut self,
        lib: &Arc<DCompLib>,
        hwnd: &HWND,
    ) -> Result<&InnerState, crate::SurfaceError> {
        if self.inner.is_none() {
            let inner = Arc::new(unsafe { InnerState::init(lib, hwnd) }?);
            remember_visual(*hwnd, &inner);
            self.inner = Some(inner);
        }
        Ok(self.inner.as_deref().unwrap())
    }
}

pub struct InnerState {
    pub visual: DirectComposition::IDCompositionVisual,
    pub device: DirectComposition::IDCompositionDevice,
    // Must be kept alive but is otherwise unused after initialization.
    pub _target: DirectComposition::IDCompositionTarget,
}

impl InnerState {
    /// Creates a DirectComposition device and a target for the given window handle.
    pub unsafe fn init(lib: &Arc<DCompLib>, hwnd: &HWND) -> Result<Self, crate::SurfaceError> {
        profiling::scope!("DCompState::init");
        let dcomp_device = lib.create_device()?;

        let target = unsafe { dcomp_device.CreateTargetForHwnd(*hwnd, false) }.map_err(|err| {
            log::error!("IDCompositionDevice::CreateTargetForHwnd failed: {err}");
            crate::SurfaceError::Other("IDCompositionDevice::CreateTargetForHwnd")
        })?;

        let visual = unsafe { dcomp_device.CreateVisual() }.map_err(|err| {
            log::error!("IDCompositionDevice::CreateVisual failed: {err}");
            crate::SurfaceError::Other("IDCompositionDevice::CreateVisual")
        })?;

        unsafe { target.SetRoot(&visual) }.map_err(|err| {
            log::error!("IDCompositionTarget::SetRoot failed: {err}");
            crate::SurfaceError::Other("IDCompositionTarget::SetRoot")
        })?;

        Ok(InnerState {
            visual,
            device: dcomp_device,
            _target: target,
        })
    }
}

// The local host can animate its exact existing composition target without
// keeping an extra target alive or exposing a borrowed raw COM pointer. The
// weak registry deliberately stays on the configure/present/UI thread; if a
// backend configures elsewhere, the host simply has no eligible visual.
struct OpeningVisual {
    inner: Weak<InnerState>,
    active_until: Option<Instant>,
    prepared: bool,
}

std::thread_local! {
    static OPENING_VISUALS: RefCell<BTreeMap<isize, OpeningVisual>> = const { RefCell::new(BTreeMap::new()) };
}

fn remember_visual(hwnd: HWND, inner: &Arc<InnerState>) {
    OPENING_VISUALS.with(|visuals| {
        let mut visuals = visuals.borrow_mut();
        visuals.retain(|_, entry| entry.inner.strong_count() != 0);
        visuals.insert(hwnd.0 as isize, OpeningVisual {
            inner: Arc::downgrade(inner),
            active_until: None,
            prepared: false,
        });
    });
}

fn opening_visual(hwnd: isize) -> Option<Arc<InnerState>> {
    OPENING_VISUALS.with(|visuals| visuals.borrow().get(&hwnd)?.inner.upgrade())
}

pub fn opening_visual_available(hwnd: isize) -> bool {
    opening_visual(hwnd).is_some()
}

/// The same registered visual must still hold the pre-armed opacity. If the
/// swapchain/target was recreated, its new visual already starts fully opaque.
pub fn opening_visual_prepared(hwnd: isize) -> bool {
    OPENING_VISUALS.with(|visuals| visuals.borrow().get(&hwnd).is_some_and(|entry| {
        entry.prepared && entry.inner.strong_count() != 0
    }))
}

pub fn opening_animation_active(hwnd: isize) -> bool {
    OPENING_VISUALS.with(|visuals| visuals.borrow().get(&hwnd).is_some_and(|entry| {
        entry.inner.strong_count() != 0 && (entry.prepared || entry.active_until.is_some_and(|until| Instant::now() < until))
    }))
}

const OPEN_SECONDS: f64 = 0.12;
pub const OPENING_PREARM_DURATION: Duration = Duration::from_millis(550);
const OPEN_INITIAL_OPACITY: f32 = 0.25;
fn opacity_coefficients() -> [f32; 4] {
    let remaining = 1.0 - OPEN_INITIAL_OPACITY;
    let duration = OPEN_SECONDS as f32;
    // Monotonic ease-out cubic from a visible first frame to full opacity.
    [OPEN_INITIAL_OPACITY, 3.0 * remaining / duration,
        -3.0 * remaining / (duration * duration),
        remaining / (duration * duration * duration)]
}

fn animate_visual(inner: &InnerState) -> windows_core::Result<()> {
    // Visual3 directly animates the existing visual. Do not add an overlay,
    // change its swapchain alpha mode, scale the HWND, or copy a presentation.
    let visual = inner.visual.cast::<DirectComposition::IDCompositionVisual3>()?;
    let animation = unsafe { inner.device.CreateAnimation()? };
    let [c0, c1, c2, c3] = opacity_coefficients();
    unsafe {
        animation.AddCubic(0.0, c0, c1, c2, c3)?;
        animation.End(OPEN_SECONDS, 1.0)?;
        if let Err(error) = visual.SetOpacity(&animation) {
            let _ = visual.SetOpacity2(1.0);
            let _ = inner.device.Commit();
            return Err(error);
        }
        if let Err(error) = inner.device.Commit() {
            // Best effort full-opacity recovery. Never leave the root visual
            // at an intentionally reduced opacity after a failed commit.
            let _ = visual.SetOpacity2(1.0);
            let _ = inner.device.Commit();
            return Err(error);
        }
    }
    Ok(())
}

/// Keep an already hidden, eligible visual at the first visible opacity.
/// The actual fade is started only after a new frame has been presented.
/// Commit is asynchronous; never wait for the compositor inside a show call.
pub fn prepare_opening_for_window(hwnd: isize) -> bool {
    let Some(inner) = opening_visual(hwnd) else { return false; };
    let Ok(visual) = inner.visual.cast::<DirectComposition::IDCompositionVisual3>() else { return false; };
    // Do not install indefinite static opacity. A constant native animation
    // has an independent opaque endpoint at the fail-open deadline even if
    // the host stops pumping its timer or a subsequent reset fails. A fresh
    // real Present replaces this holding animation with the actual short fade.
    let prepare = || -> windows_core::Result<()> {
        unsafe {
            let hold = inner.device.CreateAnimation()?;
            hold.AddCubic(0.0, OPEN_INITIAL_OPACITY, 0.0, 0.0, 0.0)?;
            hold.End(OPENING_PREARM_DURATION.as_secs_f64(), 1.0)?;
            visual.SetOpacity(&hold)?;
            inner.device.Commit()?;
        }
        Ok(())
    };
    if let Err(error) = prepare() {
        unsafe {
            let _ = visual.SetOpacity2(1.0);
            let _ = inner.device.Commit();
        }
        log::debug!("DirectComposition opening pre-arm unavailable: {error}");
        return false;
    }
    OPENING_VISUALS.with(|visuals| {
        if let Some(entry) = visuals.borrow_mut().get_mut(&hwnd) {
            if Weak::ptr_eq(&entry.inner, &Arc::downgrade(&inner)) {
                entry.prepared = true;
                entry.active_until = None;
            }
        }
    });
    true
}

/// Start one native compositor opacity animation on the exact registered
/// visual. The compositor continues without an application redraw loop.
pub fn animate_opening_for_window(hwnd: isize) -> bool {
    let Some(inner) = opening_visual(hwnd) else { return false; };
    if let Err(error) = animate_visual(&inner) {
        log::debug!("DirectComposition opening opacity unavailable: {error}");
        // A resident show may have pre-armed the visual at low opacity.
        finish_opening_for_window(hwnd);
        return false;
    }
    OPENING_VISUALS.with(|visuals| {
        if let Some(entry) = visuals.borrow_mut().get_mut(&hwnd) {
            if Weak::ptr_eq(&entry.inner, &Arc::downgrade(&inner)) {
                entry.prepared = false;
                entry.active_until = Some(Instant::now() + Duration::from_millis(200));
            }
        }
    });
    true
}

/// A rapid user close must not race an unfinished opening opacity animation.
/// Also clear the pre-armed value if a visible frame never arrived. Ordinary
/// close after the brief opening has no additional native commit.
pub fn finish_opening_for_window(hwnd: isize) {
    let inner = OPENING_VISUALS.with(|visuals| {
        let mut visuals = visuals.borrow_mut();
        let entry = visuals.get_mut(&hwnd)?;
        // The native holding animation has a bounded opaque endpoint too,
        // but cancel it immediately when possible. A completed fade already
        // ends opaque; normal close long afterwards adds no native commit.
        let prepared = core::mem::take(&mut entry.prepared);
        let animated = entry.active_until.take().is_some_and(|until| Instant::now() < until);
        if !prepared && !animated { return None; }
        entry.inner.upgrade()
    });
    let Some(inner) = inner else { return; };
    let Ok(visual) = inner.visual.cast::<DirectComposition::IDCompositionVisual3>() else { return; };
    unsafe {
        if visual.SetOpacity2(1.0).is_ok() {
            let _ = inner.device.Commit();
        }
    }
}

#[cfg(test)]
mod opening_tests {
    use super::*;

    #[test]
    fn opening_curve_is_monotonic_and_ends_opaque() {
        let [a,b,c,d] = opacity_coefficients();
        let mut last = a;
        for index in 1..=120 {
            let time = (OPEN_SECONDS * f64::from(index) / 120.0) as f32;
            let value = a + b*time + c*time*time + d*time*time*time;
            assert!(value >= last - 1e-6 && value <= 1.0 + 1e-6);
            last = value;
        }
        assert!((last - 1.0).abs() < 1e-5);
    }
}
