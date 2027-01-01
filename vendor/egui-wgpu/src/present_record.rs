//! MTT patch (see PATCHES.md): size of the last frame presented on the root
//! viewport.
//!
//! The host hides its window during startup and reveals it only once a frame
//! exists at the final window size. Counting egui passes is not enough: a pass
//! can run before the swapchain was reconfigured to the new size, and with a
//! copy-based present (Vulkan on Intel) the screen keeps showing the previous,
//! smaller frame. This records what actually reached `present`.

use std::{cell::Cell, sync::atomic::{AtomicU64, Ordering}};

/// `width << 32 | height` of the last root present; 0 before the first one.
static ROOT_PRESENT_SIZE: AtomicU64 = AtomicU64::new(0);
static ROOT_PRESENT_SERIAL: AtomicU64 = AtomicU64::new(0);
static NORMAL_ROOT_PRESENT_SERIAL: AtomicU64 = AtomicU64::new(0);

// The optional host callback belongs to the root window's UI/present thread.
// It receives no surface pointers, only the exact device and queue. It may
// signal completion or enqueue a native notification, but must never wait,
// render or reconfigure the renderer inside its callback.
thread_local! {
    static ROOT_PRESENT_HOOK: Cell<Option<RootPresentHook>> = const { Cell::new(None) };
    #[cfg(target_os = "windows")]
    static ROOT_REUSE_HOOK: Cell<Option<fn(u64, [u32; 2], &'static str)>> = const { Cell::new(None) };
    // Only the host's ordinary, live resident hide sets this hold. Cold
    // startup still needs to paint behind its cloak.
    #[cfg(target_os = "windows")]
    static ROOT_RESIDENT_HIDDEN_PAINT_HOLD: Cell<bool> = const { Cell::new(false) };
}

pub type RootPresentHook = fn(u64, [u32; 2], &wgpu::Device, &wgpu::Queue);

pub fn set_root_present_hook(hook: Option<RootPresentHook>) {
    ROOT_PRESENT_HOOK.set(hook);
}

#[cfg(target_os = "windows")]
pub fn set_root_reuse_hook(hook: Option<fn(u64, [u32; 2], &'static str)>) {
    ROOT_REUSE_HOOK.set(hook);
}

#[cfg(target_os = "windows")]
pub(crate) fn take_root_reuse_hook() -> Option<fn(u64, [u32; 2], &'static str)> {
    ROOT_REUSE_HOOK.take()
}

#[cfg(target_os = "windows")]
pub fn set_root_resident_hidden_paint_hold(held: bool) {
    ROOT_RESIDENT_HIDDEN_PAINT_HOLD.set(held);
    if !held { crate::resident_hidden_probe::set_resident_hidden_probe(None); }
}

#[cfg(target_os = "windows")]
pub fn resident_hidden_paint_held() -> bool { ROOT_RESIDENT_HIDDEN_PAINT_HOLD.get() }

#[cfg(target_os = "windows")]
pub(crate) fn skip_resident_hidden_root_paint(root: bool, _native_visible: impl FnOnce() -> Option<bool>) -> bool {
    // Host-scoped hold is logical: a proven owner-cloaked root is
    // WS_VISIBLE, but may paint only a single explicitly permitted pass.
    root && resident_hidden_paint_held()
}

pub fn last_normal_root_present_serial() -> u64 {
    NORMAL_ROOT_PRESENT_SERIAL.load(Ordering::Acquire)
}

pub fn last_root_present_serial() -> u64 {
    ROOT_PRESENT_SERIAL.load(Ordering::Acquire)
}

pub(crate) fn record_root_present(size_in_pixels: [u32; 2]) -> u64 {
    let packed = (u64::from(size_in_pixels[0]) << 32) | u64::from(size_in_pixels[1]);
    ROOT_PRESENT_SIZE.store(packed, Ordering::Release);
    ROOT_PRESENT_SERIAL.fetch_add(1, Ordering::AcqRel).wrapping_add(1)
}

/// Only a normal root Present provides the exact device/queue that submitted
/// this frame. Deferred live resize has its own completion/geometry contract.
pub(crate) fn record_normal_root_present(size: [u32; 2], device: &wgpu::Device, queue: &wgpu::Queue) {
    let serial = record_root_present(size);
    NORMAL_ROOT_PRESENT_SERIAL.store(serial, Ordering::Release);
    if let Some(hook) = ROOT_PRESENT_HOOK.get() { hook(serial, size, device, queue); }
}

/// Size in pixels of the last frame presented on the root viewport, or `None`
/// before the first present.
pub fn last_root_present_size() -> Option<[u32; 2]> {
    let packed = ROOT_PRESENT_SIZE.load(Ordering::Acquire);
    (packed != 0).then_some([(packed >> 32) as u32, packed as u32])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(target_os = "windows")]
    #[test]
    fn resident_paint_hold_requires_the_hidden_native_root() {
        set_root_resident_hidden_paint_hold(false);
        assert!(!skip_resident_hidden_root_paint(true, || panic!("cold root must render")));
        set_root_resident_hidden_paint_hold(true);
        assert!(!skip_resident_hidden_root_paint(false, || panic!("child must render")));
        assert!(skip_resident_hidden_root_paint(true, || Some(true)));
        assert!(skip_resident_hidden_root_paint(true, || None));
        assert!(skip_resident_hidden_root_paint(true, || Some(false)));
        set_root_resident_hidden_paint_hold(false);
        assert!(!skip_resident_hidden_root_paint(true, || Some(false)));
    }

    #[test]
    fn records_the_last_root_present_size() {
        record_root_present([2560, 1369]);
        assert_eq!(last_root_present_size(), Some([2560, 1369]));
        let sequence = last_root_present_serial();
        record_root_present([2560, 1369]);
        assert!(last_root_present_serial() > sequence);
    }
}
