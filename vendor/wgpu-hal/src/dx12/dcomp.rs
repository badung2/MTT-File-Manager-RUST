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
        });
    });
}

fn opening_visual(hwnd: isize) -> Option<Arc<InnerState>> {
    OPENING_VISUALS.with(|visuals| visuals.borrow().get(&hwnd)?.inner.upgrade())
}

pub fn opening_visual_available(hwnd: isize) -> bool {
    opening_visual(hwnd).is_some()
}

pub fn opening_animation_active(hwnd: isize) -> bool {
    OPENING_VISUALS.with(|visuals| visuals.borrow().get(&hwnd).is_some_and(|entry| {
        entry.inner.strong_count() != 0 && entry.active_until.is_some_and(|until| Instant::now() < until)
    }))
}

// Demo preset B, approved after the real DirectComposition preview.
pub const OPENING_ANIMATION_MILLISECONDS: u64 = 180;
const OPEN_SECONDS: f64 = OPENING_ANIMATION_MILLISECONDS as f64 / 1000.0;
const OPEN_INITIAL_OPACITY: f32 = 0.25;
// The recorded native close has centered scale ~= 0.95 + 0.05*opacity.
// Reverse that small contraction without changing the actual HWND geometry.
const OPEN_INITIAL_SCALE: f32 = 0.95 + 0.05 * OPEN_INITIAL_OPACITY;

fn ease_out_coefficients(initial: f32) -> [f32; 4] {
    let remaining = 1.0 - initial;
    let duration = OPEN_SECONDS as f32;
    [initial, 3.0 * remaining / duration,
        -3.0 * remaining / (duration * duration),
        remaining / (duration * duration * duration)]
}

fn opening_animation(
    inner: &InnerState,
    initial: f32,
) -> windows_core::Result<DirectComposition::IDCompositionAnimation> {
    let animation = unsafe { inner.device.CreateAnimation()? };
    let [c0, c1, c2, c3] = ease_out_coefficients(initial);
    unsafe {
        animation.AddCubic(0.0, c0, c1, c2, c3)?;
        animation.End(OPEN_SECONDS, 1.0)?;
    }
    Ok(animation)
}

fn reset_opening_visual(inner: &InnerState) {
    // Reset both properties in one compositor transaction. Even if a
    // cancellation fails, both native animations have identity endpoints.
    unsafe {
        let _ = inner.visual.SetTransform(None::<&DirectComposition::IDCompositionTransform>);
        if let Ok(visual) = inner.visual.cast::<DirectComposition::IDCompositionVisual3>() {
            let _ = visual.SetOpacity2(1.0);
        }
        let _ = inner.device.Commit();
    }
}

fn animate_visual(inner: &InnerState, client: [u32; 2]) -> windows_core::Result<()> {
    // Animate the existing no-redirection visual, not the HWND or swapchain.
    // An inset scale reveals the desktop beneath it; no redirected old bitmap,
    // synthetic screenshot, resize event or application repaint loop.
    let visual = inner.visual.cast::<DirectComposition::IDCompositionVisual3>()?;
    let scale = unsafe { inner.device.CreateScaleTransform()? };
    let opacity_animation = opening_animation(inner, OPEN_INITIAL_OPACITY)?;
    let scale_animation = opening_animation(inner, OPEN_INITIAL_SCALE)?;
    let transform = scale.cast::<DirectComposition::IDCompositionTransform>()?;
    unsafe {
        scale.SetCenterX2(client[0] as f32 * 0.5)?;
        scale.SetCenterY2(client[1] as f32 * 0.5)?;
        scale.SetScaleX(&scale_animation)?;
        scale.SetScaleY(&scale_animation)?;
    }
    // Configure the transform off-tree; publish the matched curves together.
    let result = unsafe {
        inner.visual.SetTransform(&transform)
            .and_then(|()| visual.SetOpacity(&opacity_animation))
            .and_then(|()| inner.device.Commit())
    };
    if let Err(error) = result {
        reset_opening_visual(inner);
        return Err(error);
    }
    Ok(())
}

/// Start synchronized native opacity and centered scale at the ready reveal.
/// The compositor continues independently of the application's render loop.
pub fn animate_opening_for_window(hwnd: isize, client: [u32; 2]) -> bool {
    if client.contains(&0) { return false; }
    let Some(inner) = opening_visual(hwnd) else { return false; };
    if let Err(error) = animate_visual(&inner, client) {
        log::debug!("DirectComposition opening motion unavailable: {error}");
        return false;
    }
    OPENING_VISUALS.with(|visuals| {
        if let Some(entry) = visuals.borrow_mut().get_mut(&hwnd) {
            if Weak::ptr_eq(&entry.inner, &Arc::downgrade(&inner)) {
                entry.active_until = Some(Instant::now() + Duration::from_millis(OPENING_ANIMATION_MILLISECONDS + 80));
            }
        }
    });
    true
}

/// A real input, resize or rapid close must not race a scaled root visual.
/// A completed animation already ends at identity; ordinary close later adds
/// no native compositor commit.
pub fn finish_opening_for_window(hwnd: isize) {
    let inner = OPENING_VISUALS.with(|visuals| {
        let mut visuals = visuals.borrow_mut();
        let entry = visuals.get_mut(&hwnd)?;
        if !entry.active_until.take().is_some_and(|until| Instant::now() < until) { return None; }
        entry.inner.upgrade()
    });
    if let Some(inner) = inner { reset_opening_visual(&inner); }
}

#[cfg(test)]
mod opening_tests {
    use super::*;

    #[test]
    fn opening_curve_is_monotonic_and_ends_opaque() {
        let [a,b,c,d] = ease_out_coefficients(OPEN_INITIAL_OPACITY);
        let mut last = a;
        for index in 1..=120 {
            let time = (OPEN_SECONDS * f64::from(index) / 120.0) as f32;
            let value = a + b*time + c*time*time + d*time*time*time;
            assert!(value >= last - 1e-6 && value <= 1.0 + 1e-6);
            last = value;
        }
        assert!((last - 1.0).abs() < 1e-5);
    }

    #[test]
    fn scale_is_centered_and_matches_native_close_inverse() {
        assert_eq!(OPENING_ANIMATION_MILLISECONDS, 180);
        assert_eq!(OPEN_INITIAL_OPACITY, 0.25);
        assert!((OPEN_INITIAL_SCALE - 0.9625).abs() < 1e-6);
        let opacity = ease_out_coefficients(OPEN_INITIAL_OPACITY);
        let scale = ease_out_coefficients(OPEN_INITIAL_SCALE);
        let evaluate = |[a,b,c,d]: [f32; 4], t: f32| a+b*t+c*t*t+d*t*t*t;
        let center = 1541.0 / 2.0;
        let mut previous = OPEN_INITIAL_SCALE;
        for index in 0..=180 {
            let t = OPEN_SECONDS as f32 * index as f32 / 180.0;
            let alpha = evaluate(opacity, t);
            let factor = evaluate(scale, t);
            assert!((factor - (0.95 + 0.05 * alpha)).abs() < 1e-5);
            assert!(factor >= previous - 1e-6 && factor <= 1.0 + 1e-6);
            let left = center - center * factor;
            let right = center + center * factor;
            assert!((left + right - center * 2.0).abs() < 1e-4);
            previous = factor;
        }
        assert!((previous - 1.0).abs() < 1e-5);
    }

}
