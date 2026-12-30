use eframe::egui::{self, Color32, ColorImage, FontFamily, Pos2, Rect, Shape, TextureHandle};
use lru::LruCache;
use std::cell::Cell;
use std::num::NonZeroUsize;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const CACHE_ENTRIES: usize = 192;
const CACHE_BYTES: usize = 8 * 1024 * 1024;
const CACHE_MISSES_PER_PASS: usize = 12;

thread_local! {
    static BACKGROUND: Cell<Option<Color32>> = const { Cell::new(None) };
}

pub(super) fn with_background<R>(fill: Color32, paint: impl FnOnce() -> R) -> R {
    struct Restore(Option<Color32>);
    impl Drop for Restore {
        fn drop(&mut self) {
            BACKGROUND.set(self.0);
        }
    }
    let _restore = Restore(BACKGROUND.replace((fill.a() == 255).then_some(fill)));
    paint()
}

#[repr(C)]
struct Bitmap {
    rgba: *mut u8,
    width: u32,
    height: u32,
    left_pad: f32,
    baseline: f32,
    advance: f32,
}

unsafe extern "C" {
    fn mtt_native_text_profile() -> u64;
    fn mtt_native_text_render(
        text: *const u16,
        len: u32,
        points: f32,
        pixels_per_point: f32,
        max_width: f32,
        foreground: u32,
        background: u32,
        opaque: u32,
    ) -> Bitmap;
    fn mtt_native_text_free(bytes: *mut u8);
}

impl Drop for Bitmap {
    fn drop(&mut self) {
        // SAFETY: the bridge returns either null or a buffer owned by this value.
        unsafe { mtt_native_text_free(self.rgba) }
    }
}

fn rgb(color: Color32) -> u32 {
    u32::from_be_bytes([0, color.r(), color.g(), color.b()])
}

#[derive(Hash, PartialEq, Eq)]
struct Key {
    text: String,
    points: u32,
    dpi: u32,
    width: u32,
    foreground: Color32,
    background: Option<Color32>,
}

#[derive(Clone)]
struct Rendered {
    texture: TextureHandle,
    left_pad: f32,
    baseline: f32,
    advance: f32,
    bytes: usize,
}

fn rasterize(ctx: &egui::Context, key: &Key) -> Option<Rendered> {
    let utf16: Vec<u16> = key.text.encode_utf16().collect();
    // SAFETY: UTF-16 is read-only and the caller provides its exact length.
    // The bridge validates sizes and never retains the input.
    let bitmap = unsafe {
        mtt_native_text_render(
            utf16.as_ptr(),
            utf16.len().try_into().ok()?,
            f32::from_bits(key.points),
            f32::from_bits(key.dpi),
            f32::from_bits(key.width),
            rgb(key.foreground),
            key.background.map_or(0, rgb),
            u32::from(key.background.is_some()),
        )
    };
    if bitmap.rgba.is_null() || !(1..=2048).contains(&bitmap.width) || !(1..=256).contains(&bitmap.height) {
        return None;
    }
    let size = [bitmap.width as usize, bitmap.height as usize];
    let bytes = size[0] * size[1] * 4;
    // SAFETY: the bridge allocated width*height*4 initialized bytes; the
    // borrowed view does not outlive Bitmap.
    let rgba = unsafe { std::slice::from_raw_parts(bitmap.rgba, bytes) };
    let texture = ctx.load_texture(
        "Windows text",
        ColorImage::from_rgba_premultiplied(size, rgba),
        egui::TextureOptions::NEAREST,
    );
    Some(Rendered {
        texture,
        left_pad: bitmap.left_pad,
        baseline: bitmap.baseline,
        advance: bitmap.advance,
        bytes,
    })
}

struct Cache {
    entries: LruCache<Key, Option<Rendered>>,
    bytes: usize,
    profile: Option<u64>,
    profile_checked: Option<Instant>,
    pass: u64,
    misses: usize,
}

impl Default for Cache {
    fn default() -> Self {
        Self {
            entries: LruCache::new(NonZeroUsize::new(CACHE_ENTRIES).unwrap()),
            bytes: 0,
            profile: None,
            profile_checked: None,
            pass: 0,
            misses: 0,
        }
    }
}

impl Cache {
    fn image(&mut self, ctx: &egui::Context, key: Key) -> Option<Rendered> {
        let pass = ctx.cumulative_pass_nr();
        if self.pass != pass {
            self.pass = pass;
            self.misses = 0;
        }
        if self.profile_checked.is_none_or(|at| at.elapsed() >= Duration::from_millis(250)) {
            // SAFETY: no arguments, and the bridge owns its thread-local COM objects.
            let profile = unsafe { mtt_native_text_profile() };
            self.profile_checked = Some(Instant::now());
            if self.profile != Some(profile) {
                self.entries.clear();
                self.bytes = 0;
                self.profile = Some(profile);
            }
        }
        if let Some(found) = self.entries.get(&key) {
            return found.clone();
        }
        if self.misses >= CACHE_MISSES_PER_PASS {
            ctx.request_repaint_after(Duration::from_millis(16));
            return None;
        }
        self.misses += 1;
        let render = rasterize(ctx, &key);
        self.bytes += render.as_ref().map_or(0, |render| render.bytes);
        if let Some((_, Some(evicted))) = self.entries.push(key, render.clone()) {
            self.bytes -= evicted.bytes;
        }
        while self.bytes > CACHE_BYTES {
            if let Some((_, Some(evicted))) = self.entries.pop_lru() {
                self.bytes -= evicted.bytes;
            }
        }
        render
    }
}

pub(super) struct Position {
    shape: egui::layers::ShapeIdx,
    available_width: Option<f32>,
    scale: f32,
}

pub(super) fn begin(ui: &egui::Ui, available_width: Option<f32>) -> Option<Position> {
    // A fading parent also fades the backing. Do not replace any text in
    // that transient compositing state, and keep the normal egui fade.
    if ui.opacity() < 1.0 || (!ui.is_enabled() && available_width.is_none()) {
        return None;
    }
    let scale = super::super::selection::default_native_scale(ui.ctx())?;
    let layer = ui.layer_id();
    let shape = ui.ctx().graphics(|layers| {
        layers.get(layer).map_or(egui::layers::ShapeIdx(0), |list| list.next_idx())
    });
    Some(Position { shape, available_width, scale })
}

// Only switch the scripts this renderer was tuned for. Other names retain the
// existing font fallback (especially language-specific Japanese/Chinese Han).
fn supported_text(text: &str) -> bool {
    !text.is_empty()
        && text.len() <= 1024
        && text.chars().all(|ch| {
            matches!(ch as u32,
                0x0020..=0x007E | 0x00A0..=0x024F | 0x0300..=0x036F |
                0x1100..=0x11FF | 0x2010..=0x2027 | 0x3130..=0x318F |
                0xA960..=0xA97F | 0xAC00..=0xD7FF | 0xFFA0..=0xFFDC)
        })
}

fn has_latin_or_digits(text: &str) -> bool {
    text.chars().any(|ch| {
        ch.is_ascii_alphanumeric()
            || matches!(ch as u32, 0x00C0..=0x024F) && ch != '×' && ch != '÷'
    })
}

pub(super) fn finish(ui: &egui::Ui, position: Option<Position>, uniform_backing: bool) {
    let Some(position) = position else { return };
    let ctx = ui.ctx();
    let layer = ui.layer_id();
    if ctx.layer_transform_to_global(layer).is_some_and(|transform| transform != egui::emath::TSTransform::IDENTITY) {
        return;
    }

    let Some((paint, clip)) = ctx.graphics(|layers| {
        let list = layers.get(layer)?;
        if list.next_idx().0 != position.shape.0 + 1 {
            return None;
        }
        let entry = list.all_entries().nth(position.shape.0)?;
        if let Shape::Text(paint) = &entry.shape {
            Some((paint.clone(), entry.clip_rect))
        } else {
            None
        }
    }) else {
        return;
    };
    let galley = &paint.galley;
    if paint.angle != 0.0 || paint.opacity_factor != 1.0 || !paint.underline.is_empty()
        || galley.elided || galley.rows.len() != 1 || galley.job.sections.len() != 1 {
        return;
    }
    let row = &galley.rows[0];
    // Selection inserts extra vertices. Leave that glyph mesh untouched.
    if row.visuals.glyph_vertex_range.len() != row.visuals.mesh.vertices.len() {
        return;
    }
    let format = &galley.job.sections[0].format;
    if format.font_id.family != FontFamily::Proportional || format.italics {
        return;
    }
    let Some(glyph) = row.glyphs.first() else { return };
    let original = galley.text();
    if !supported_text(original) {
        return;
    }
    let foreground = paint.override_text_color.unwrap_or(
        if format.color == Color32::PLACEHOLDER { paint.fallback_color } else { format.color },
    );
    if foreground.a() != 255 {
        return;
    }

    let dpi = ctx.pixels_per_point();
    if !dpi.is_finite() || !(0.5..=5.0).contains(&dpi) {
        return;
    }
    let width = position.available_width.unwrap_or(row.size.x + 2.0);
    if !width.is_finite() || !(4.0..=2048.0).contains(&width) {
        return;
    }
    let key = Key {
        text: original.to_owned(),
        points: (format.font_id.size * position.scale).to_bits(),
        dpi: dpi.to_bits(),
        width: ((width * dpi).floor() / dpi).to_bits(),
        foreground,
        background: (uniform_backing && has_latin_or_digits(original))
            .then(|| BACKGROUND.get())
            .flatten(),
    };
    let cache = ctx.data_mut(|data| {
        data.get_temp_mut_or_default::<Arc<Mutex<Cache>>>(egui::Id::new("native_windows_text"))
            .clone()
    });
    let Some(rendered) = cache.lock().ok().and_then(|mut cache| cache.image(ctx, key)) else { return };
    if rendered.advance > width {
        return;
    }

    // Match the old baseline, and keep the native image exactly one texel per
    // physical pixel. The bitmap contains its own margins on all edges.
    let snap = |v: f32| (v * dpi).round() / dpi;
    let x = paint.pos.x + row.pos.x + row.glyphs[0].pos.x;
    let y = paint.pos.y + row.pos.y + glyph.pos.y;
    let native = Rect::from_min_size(
        Pos2::new(snap(x - rendered.left_pad), snap(y - rendered.baseline)),
        rendered.texture.size_vec2() / dpi,
    );
    if !native.intersects(clip) {
        return;
    }
    let image = Shape::image(
        rendered.texture.id(),
        native,
        Rect::from_min_max(Pos2::ZERO, Pos2::new(1.0, 1.0)),
        Color32::WHITE,
    );
    ui.painter().with_clip_rect(clip).set(position.shape, image);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn opaque_native_text_keeps_a_clean_margin_and_transparent_text_keeps_alpha() {
        // SAFETY: initializes the Windows font factory, no borrowed arguments.
        unsafe { mtt_native_text_profile() };
        let text: Vec<u16> = "Nexon 한글 ㅣ-2026.txt".encode_utf16().collect();
        for scale in [1.0, 1.25, 1.5] {
            for opaque in [0, 1] {
                // SAFETY: valid UTF-16, validated length, owned output.
                let bitmap = unsafe {
                    mtt_native_text_render(
                        text.as_ptr(),
                        text.len() as u32,
                        13.0,
                        scale,
                        220.0,
                        0,
                        0xFFFFFF,
                        opaque,
                    )
                };
                assert!(!bitmap.rgba.is_null());
                assert!(bitmap.advance > 0.0 && bitmap.advance < 220.0);
                let size = [bitmap.width as usize, bitmap.height as usize];
                // SAFETY: the bitmap owns width*height*4 initialized bytes.
                let data = unsafe { std::slice::from_raw_parts(bitmap.rgba, size[0] * size[1] * 4) };
                let pixel = |x, y| &data[4 * (y * size[0] + x)..4 * (y * size[0] + x) + 4];
                let clear = [0; 4];
                for x in 0..size[0] {
                    assert_eq!(pixel(x, 0), &clear);
                    assert_eq!(pixel(x, size[1] - 1), &clear);
                }
                for y in 0..size[1] {
                    assert_eq!(pixel(0, y), &clear);
                    assert_eq!(pixel(size[0] - 1, y), &clear);
                }
                if opaque == 1 {
                    assert!(data.chunks_exact(4).all(|pixel| pixel[3] == 255 || pixel == &clear));
                    assert!(data.chunks_exact(4).any(|pixel| pixel[3] == 255 && pixel[0] < 255));
                } else {
                    assert!(data.chunks_exact(4).all(|pixel| pixel[0] == pixel[1] && pixel[1] == pixel[2]));
                    assert!(data.chunks_exact(4).any(|pixel| pixel[3] > 0));
                }
            }
        }
    }

    #[test]
    fn file_name_keeps_original_shape_when_native_metrics_do_not_fit() {
        let ctx = egui::Context::default();
        let raw = egui::RawInput {
            screen_rect: Some(Rect::from_min_size(Pos2::ZERO, egui::vec2(800.0, 500.0))),
            ..Default::default()
        };
        let frame = ctx.run_ui(raw, |ui| {
            super::super::with_background(Color32::WHITE, || {
                for (y, width) in [(20.0, 250.0), (60.0, 7.0)] {
                    super::super::file_name(
                        ui, Pos2::new(12.0, y), "Nexon…문서.txt".into(),
                        egui::FontId::proportional(12.0), Color32::BLACK, width, true,
                    );
                }
            });
        });
        assert!(frame.shapes.iter().any(|shape| matches!(&shape.shape, Shape::Mesh(mesh)
            if matches!(mesh.texture_id, egui::TextureId::Managed(id) if id > 0))));
        assert!(frame.shapes.iter().any(|shape| matches!(&shape.shape, Shape::Text(text)
            if text.galley.text() == "Nexon…문서.txt")));
    }

    #[test]
    fn faded_settings_keep_native_images_off_the_translucent_card() {
        let ctx = egui::Context::default();
        let raw = egui::RawInput {
            screen_rect: Some(Rect::from_min_size(Pos2::ZERO, egui::vec2(800.0, 500.0))),
            ..Default::default()
        };
        let frame = ctx.run_ui(raw, |ui| {
            super::super::with_background(Color32::WHITE, || {
                ui.set_opacity(0.8);
                super::super::static_label(ui, egui::RichText::new("Windows에 설치된 글꼴")
                    .size(14.0).color(Color32::BLACK), true);
            });
        });
        assert!(frame.shapes.iter().any(|shape| matches!(&shape.shape, Shape::Text(text)
            if text.galley.text() == "Windows에 설치된 글꼴")));
        assert!(!frame.shapes.iter().any(|shape| matches!(&shape.shape, Shape::Mesh(mesh)
            if matches!(mesh.texture_id, egui::TextureId::Managed(id) if id > 0))));
        assert!(!has_latin_or_digits("인터페이스 글꼴 ㅣ"));
        assert!(has_latin_or_digits("Windows에 설치"));
    }

    #[test]
    fn other_writing_systems_keep_the_existing_fallback() {
        assert!(supported_text("Nexon…한글 ㅣ-2026.txt"));
        assert!(supported_text("Épée Windows에"));
        assert!(!supported_text("汉字かな.docx"));
        assert!(!supported_text("日本語（한국어）"));
        assert!(!supported_text("한글🚀.txt"));
        assert!(!supported_text("한글\t.txt"));
    }

    #[test]
    fn ordinary_settings_label_keeps_egui_layout_and_swaps_only_paint() {
        use std::cell::RefCell;
        let output = RefCell::new(None);
        let ctx = egui::Context::default();
        let raw = egui::RawInput {
            screen_rect: Some(Rect::from_min_size(Pos2::ZERO, egui::vec2(800.0, 500.0))),
            ..Default::default()
        };
        let frame = ctx.run_ui(raw, |ui| {
            let caption = "Windows에 설치된 글꼴";
            let text = || egui::RichText::new(caption).size(14.0).color(Color32::BLACK);
            let plain = ui.label(text());
            let native = super::super::with_background(Color32::WHITE, || {
                super::super::static_label(ui, text(), true)
            });
            *output.borrow_mut() = Some((plain.rect.size(), native.rect.size()));
        });
        let (plain_size, native_size) = output.into_inner().unwrap();
        assert_eq!(plain_size, native_size);
        assert!(frame.shapes.iter().any(|shape| matches!(&shape.shape, Shape::Mesh(mesh)
            if matches!(mesh.texture_id, egui::TextureId::Managed(id) if id > 0))));
    }
}
