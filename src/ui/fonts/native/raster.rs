//! Application-side Windows FFI. The vendor remains free of unsafe code.
use eframe::egui;
use egui::epaint::text::{
    NativeGlyphMask, NativeGlyphRequest, install_native_glyph_rasterizer,
    invalidate_native_glyph_atlases,
};
use std::{
    cell::RefCell,
    sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering},
};

const CAPACITY: usize = 256 * 256;
static HWND: AtomicUsize = AtomicUsize::new(0);
static PROFILE: AtomicU64 = AtomicU64::new(0);
static RGB: AtomicBool = AtomicBool::new(false);
static LIGHT_TEXT: AtomicBool = AtomicBool::new(false);
static GRAY_HITS: AtomicUsize = AtomicUsize::new(0);
static RGB_HITS: AtomicUsize = AtomicUsize::new(0);
static NATIVE_MISSES: AtomicUsize = AtomicUsize::new(0);

#[repr(C)]
#[derive(Default)]
struct Mask {
    x: i32,
    y: i32,
    width: i32,
    height: i32,
    rgb: u32,
}

unsafe extern "C" {
    fn mtt_native_glyph_profile(hwnd: usize) -> u64;
    fn mtt_native_glyph_mask(
        font: u32, index: u32, glyph: u32, size: f32, frac: f32,
        hwnd: usize, profile: u64, light_text: u32, allow_rgb: u32,
        out: *mut Mask, gray: *mut u8, rgb: *mut u8, capacity: i32,
    ) -> i32;
}

struct Scratch {
    gray: Vec<u8>,
    rgb: Vec<[u8; 3]>,
}
thread_local! {
    static SCRATCH: RefCell<Scratch> = RefCell::new(Scratch {
        gray: vec![0; CAPACITY], rgb: vec![[0; 3]; CAPACITY],
    });
}

// Match only names assigned by the installed system-font catalog, including
// its scaled aliases. User-chosen fonts/icons and unsupported variable axes
// retain upstream rendering; no glyph IDs are applied to another face.
fn system_face(name: &str) -> Option<u32> {
    Some(match name.strip_prefix("scaled_ui_").unwrap_or(name) {
        "segoe_ui_variable" => 0,
        "segoe_ui" => 1,
        "segoe_ui_symbol" => 2,
        "ms_yahei" => 3,
        "ms_jhenghei" => 4,
        "yu_gothic" => 5,
        "ms_gothic" => 6,
        "malgun" => 7,
        _ => return None,
    })
}

pub(super) fn rasterize(req: NativeGlyphRequest<'_>) -> Option<NativeGlyphMask> {
    let face = system_face(req.face_name)?;
    let profile = PROFILE.load(Ordering::Acquire);
    if profile == 0 {
        return None;
    }
    // Latin is supplied by Segoe UI. CJK and symbol faces prefer grayscale,
    // even on the opaque surface, preserving their fine horizontal stems.
    let allow_rgb = RGB.load(Ordering::Relaxed) && !req.is_cjk && face <= 1;
    let light_text = LIGHT_TEXT.load(Ordering::Relaxed);
    let hwnd = HWND.load(Ordering::Relaxed);
    let result = SCRATCH.with(|scratch| {
        let mut scratch = scratch.try_borrow_mut().ok()?;
        let mut mask = Mask::default();
        let rgb = if allow_rgb {
            scratch.rgb.as_mut_ptr().cast::<u8>()
        } else {
            std::ptr::null_mut()
        };
        // SAFETY: Native code receives only an allowlisted font ID and exact
        // glyph index, two caller-owned buffers of CAPACITY pixels, and a DTO.
        // It validates dimensions and bounds before writing; retains no pointer.
        let ok = unsafe {
            mtt_native_glyph_mask(
                face, req.font_index, req.glyph_id, req.physical_size, req.subpixel_x,
                hwnd, profile, light_text as u32, allow_rgb as u32, &mut mask,
                scratch.gray.as_mut_ptr(), rgb, CAPACITY as i32,
            )
        };
        if ok != 1 || mask.width < 0 || mask.height < 0 {
            return None;
        }
        let (width, height) = (mask.width as usize, mask.height as usize);
        let len = width.checked_mul(height)?;
        if width > 256 || height > 256 || len > CAPACITY || mask.rgb > 1 ||
            (mask.rgb != 0 && !allow_rgb)
        {
            return None;
        }
        let rgb = (mask.rgb != 0).then(|| scratch.rgb[..len].to_vec());
        Some(NativeGlyphMask {
            x: mask.x, y: mask.y, width, height,
            gray: scratch.gray[..len].to_vec(), rgb,
        })
    });
    let (count, counter_kind) = match &result {
        Some(mask) if mask.rgb.is_some() => (&RGB_HITS, "rgb"),
        Some(_) => (&GRAY_HITS, "gray"),
        None => (&NATIVE_MISSES, "fallback"),
    };
    let n = count.fetch_add(1, Ordering::Relaxed) + 1;
    // Diagnostic counters contain no text, file names, or glyph data.
    if n == 1 || n.is_multiple_of(1024) {
        log::info!("[NATIVE-TEXT] {counter_kind} cache-miss glyphs={n}");
    }
    result
}

pub(super) fn refresh_profile(hwnd: usize) -> bool {
    // SAFETY: HWND is a verified application window handle (or zero before
    // creation). The bridge holds no Rust data or borrowed pointer.
    let new = unsafe { mtt_native_glyph_profile(hwnd) };
    let old = PROFILE.swap(new, Ordering::AcqRel);
    if old != new {
        log::info!("[NATIVE-TEXT] display rendering profile changed available={}",new!=0);
        true
    } else {
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn installed_system_face_names_only() {
        assert_eq!(system_face("segoe_ui_variable"),Some(0));
        assert_eq!(system_face("scaled_ui_segoe_ui_variable"),Some(0));
        assert_eq!(system_face("malgun"),Some(7));
        assert_eq!(system_face("user_ui_font"),None);
        assert_eq!(system_face("scaled_ui_icon"),None);
    }

    #[test]
    fn actual_native_masks_are_nonempty_with_valid_bounds() {
        if !refresh_profile(0) && PROFILE.load(Ordering::Acquire)==0 {
            panic!("Windows DirectWrite profile not available");
        }
        let request=NativeGlyphRequest {
            face_name:"segoe_ui",font_index:0,glyph_id:36,
            physical_size:13.5,subpixel_x:0.25,is_cjk:false,
        };
        let gray=rasterize(request).expect("installed Segoe UI raster failed");
        assert!(gray.width>0 && gray.height>0);
        assert_eq!(gray.gray.len(),gray.width*gray.height);
        assert!(gray.gray.iter().any(|v| *v>0));
        assert!(gray.rgb.is_none());
        let mut dark=request;
        dark.subpixel_x=0.;
        LIGHT_TEXT.store(true,Ordering::Release);
        let light=rasterize(dark).expect("light text raster failed");
        LIGHT_TEXT.store(false,Ordering::Release);
        assert!(light.gray.iter().any(|v| *v>0));
    }
}

pub(super) fn initialize(hwnd:usize, allow_rgb:bool, light_text:bool) {
    HWND.store(hwnd, Ordering::Release);
    RGB.store(allow_rgb, Ordering::Release);
    LIGHT_TEXT.store(light_text, Ordering::Release);
    refresh_profile(hwnd);
    let _ = install_native_glyph_rasterizer(rasterize);
    invalidate_native_glyph_atlases();
}
pub(super) fn update_theme(light_text:bool) -> bool {
    LIGHT_TEXT.swap(light_text,Ordering::AcqRel)!=light_text
}
