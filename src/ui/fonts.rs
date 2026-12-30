// Modified in the Korean Windows fork: system typography and Korean fallback.
//! Windows system-font loading shared by the main window and the standalone
//! viewer subprocesses.
//!
//! egui's bundled fonts only cover Latin/Cyrillic, so CJK text (and CJK file
//! names) render as tofu boxes unless the system fonts are loaded explicitly.
//! Windows Explorer relies on OS font fallback; egui does not.

use eframe::egui;
use std::sync::OnceLock;

mod catalog;
pub(crate) mod layout;
pub(crate) mod native;
#[cfg(windows)]
mod registry;
pub(crate) mod selection;
pub(crate) mod sizing;

/// Slightly strengthen partially covered pixels on light backgrounds. This
/// changes edge coverage, not glyph size or layout; keep dark-mode compensation.
pub(crate) fn apply_text_contrast(ctx: &egui::Context) {
    ctx.global_style_mut(|style| {
        style.visuals.text_options.color_transfer_function = if style.visuals.dark_mode {
            egui::epaint::FontColorTransferFunction::DARK_MODE_DEFAULT
        } else {
            egui::epaint::FontColorTransferFunction::Gamma(0.85)
        };
    });
}

// User-selected font collections still need the face index provided by fontdb.
fn hinted_font(data: Vec<u8>, index: u32, family: &str) -> egui::FontData {
    let is_malgun = family.eq_ignore_ascii_case("Malgun Gothic") || family == "맑은 고딕";
    let mut font = with_hinting(egui::FontData::from_owned(data), false, is_malgun);
    font.index = index;
    font
}

fn with_hinting(data: egui::FontData, is_segoe: bool, is_malgun: bool) -> egui::FontData {
    // Keep Segoe's fractional spacing. On Malgun, avoid full horizontal
    // grid-fitting, which hardens or distorts thin stems at small UI sizes.
    data.tweak(egui::FontTweak {
        hinting: Some(true),
        hinting_target: egui::epaint::text::HintingTarget::Smooth(
            egui::epaint::text::SmoothHinting {
                light: false,
                symmetric_rendering: is_malgun,
                preserve_linear_metrics: is_segoe || is_malgun,
            },
        ),
        subpixel_binning: Some(is_segoe),
        ..Default::default()
    })
}

enum FontBytes {
    #[cfg(windows)]
    Mapped {
        view: memmap2::Mmap,
        _file: std::fs::File,
    },
    Owned(Vec<u8>),
}

impl FontBytes {
    fn load(path: &std::path::Path) -> Option<Self> {
        #[cfg(windows)]
        {
            use std::os::windows::fs::OpenOptionsExt;
            use windows::Win32::Storage::FileSystem::{FILE_SHARE_DELETE, FILE_SHARE_READ};

            if let Ok(file) = std::fs::File::options()
                .read(true)
                .share_mode(FILE_SHARE_READ.0 | FILE_SHARE_DELETE.0)
                .open(path)
            {
                // SAFETY: only fixed Windows fallback fonts are mapped. Keep the
                // handle denying writes for the view's lifetime. Replacing the
                // file by rename leaves the original mapped file intact.
                if let Ok(view) = unsafe { memmap2::Mmap::map(&file) } {
                    return Some(Self::Mapped { view, _file: file });
                }
            }
        }
        std::fs::read(path).ok().map(Self::Owned)
    }

    fn as_slice(&self) -> &[u8] {
        match self {
            #[cfg(windows)]
            Self::Mapped { view, .. } => view,
            Self::Owned(bytes) => bytes,
        }
    }
}

// Scaling creates independent FontData aliases, and epaint clones each face
// again when building its blobs. Borrow one immutable buffer per fixed fallback
// in the manager. Never retain user-selected fonts or previews in these slots.
struct Fallback {
    key: &'static str,
    file: &'static str,
    bytes: OnceLock<Option<FontBytes>>,
}

impl Fallback {
    const fn new(key: &'static str, file: &'static str) -> Self {
        Self {
            key,
            file,
            bytes: OnceLock::new(),
        }
    }

    fn is_ui_segoe(&self) -> bool {
        matches!(self.key, "segoe_ui_variable" | "segoe_ui")
    }

    fn shared(&'static self, dir: &std::path::Path) -> Option<egui::FontData> {
        let bytes = self
            .bytes
            .get_or_init(|| FontBytes::load(&dir.join(self.file)));
        let data = egui::FontData::from_static(bytes.as_ref()?.as_slice());
        Some(self.hinted(data))
    }

    fn hinted(&self, data: egui::FontData) -> egui::FontData {
        with_hinting(data, self.is_ui_segoe(), self.key == "malgun")
    }
}

static SYSTEM_FONTS: [Fallback; 8] = [
    Fallback::new("segoe_ui_variable", "SegUIVar.ttf"),
    Fallback::new("segoe_ui", "segoeui.ttf"),
    Fallback::new("segoe_ui_symbol", "seguisym.ttf"),
    Fallback::new("ms_yahei", "msyh.ttc"),
    Fallback::new("ms_jhenghei", "msjh.ttc"),
    Fallback::new("yu_gothic", "YuGothR.ttc"),
    Fallback::new("ms_gothic", "msgothic.ttc"),
    Fallback::new("malgun", "malgun.ttf"),
];

fn locale_is(locale: &str, primary: &str) -> bool {
    locale
        .split('-')
        .next()
        .is_some_and(|language| language.eq_ignore_ascii_case(primary))
}

fn prefer_korean_fonts(locale: &str) -> bool {
    // Explicit Chinese/Japanese choices must retain their own Han glyphs.
    if locale_is(locale, "zh") || locale_is(locale, "ja") {
        return false;
    }
    #[cfg(windows)]
    if crate::infrastructure::windows::installer_language::uses_korean_ui() {
        return true;
    }
    locale_is(locale, "ko")
}

/// Put Malgun before other system CJK faces for Korean UI, but after those
/// faces for other locales. Leave custom and embedded font ordering intact.
pub(super) fn apply_korean_fallback_order(fonts: &mut egui::FontDefinitions, locale: &str) {
    let prefer_korean = prefer_korean_fonts(locale);
    let is_other_cjk = |name: &String| {
        matches!(
            name.as_str(),
            "ms_yahei" | "ms_jhenghei" | "yu_gothic" | "ms_gothic"
        )
    };
    for family in [egui::FontFamily::Proportional, egui::FontFamily::Monospace] {
        let Some(names) = fonts.families.get_mut(&family) else {
            continue;
        };
        let Some(index) = names.iter().position(|name| name == "malgun") else {
            continue;
        };
        let malgun = names.remove(index);
        let insertion = if prefer_korean {
            names.iter().position(is_other_cjk)
        } else {
            names.iter().rposition(is_other_cjk).map(|last| last + 1)
        };
        names.insert(insertion.unwrap_or(index), malgun);
    }
}

/// Load the primary Windows face and the appropriate CJK fallback for the
/// first frame. The asynchronous loader adds the rest of the system catalog.
pub(crate) fn install_startup_system_fonts(fonts: &mut egui::FontDefinitions, language: &str) {
    install_fallbacks(fonts, true, Some(language));
}

/// Loads Windows user-interface faces into the proportional and monospace
/// families. Best-effort: missing files are skipped, including Segoe UI
/// Variable on older Windows versions. No fonts are distributed by the app.
pub fn install_system_fonts(fonts: &mut egui::FontDefinitions) {
    install_fallbacks(fonts, false, None);
}

pub(crate) fn install_manager_fonts(fonts: &mut egui::FontDefinitions) {
    install_fallbacks(fonts, true, None);
}

fn install_fallbacks(fonts: &mut egui::FontDefinitions, shared: bool, startup: Option<&str>) {
    // Read the same protected OS font directory used by DirectWrite. A
    // caller-controlled WINDIR must not silently change glyph identity.
    #[cfg(windows)]
    let fonts_dir = {
        use std::os::windows::ffi::OsStringExt;
        use windows::Win32::System::SystemInformation::GetWindowsDirectoryW;
        let mut buffer = [0u16; 261];
        // SAFETY: writable buffer; the returned length is validated.
        let len = unsafe { GetWindowsDirectoryW(Some(&mut buffer)) } as usize;
        if len == 0 || len >= buffer.len() { return; }
        std::path::PathBuf::from(std::ffi::OsString::from_wide(&buffer[..len])).join("Fonts")
    };
    #[cfg(not(windows))]
    let Some(fonts_dir) = std::env::var_os("WINDIR")
        .map(std::path::PathBuf::from)
        .map(|windows_dir| windows_dir.join("Fonts"))
    else {
        return;
    };
    let locale = rust_i18n::locale();
    let language = startup.unwrap_or(&locale);
    let mut segoe = Vec::new();
    let mut fallback: Vec<String> = Vec::new();
    for face in &SYSTEM_FONTS {
        if let Some(language) = startup {
            let first_cjk = (prefer_korean_fonts(language) && face.key == "malgun")
                || (locale_is(language, "zh") && face.key == "ms_yahei");
            if !face.is_ui_segoe() && !first_cjk {
                continue;
            }
        }
        if face.key == "ms_gothic" && fallback.iter().any(|name| name == "yu_gothic") {
            continue;
        }
        let font = if shared {
            face.shared(&fonts_dir)
        } else {
            std::fs::read(fonts_dir.join(face.file))
                .ok()
                .map(|bytes| face.hinted(egui::FontData::from_owned(bytes)))
        };
        if let Some(font) = font {
            let key = face.key.to_owned();
            fonts
                .font_data
                .insert(key.clone(), std::sync::Arc::new(font));
            if face.is_ui_segoe() {
                segoe.push(key);
            } else {
                fallback.push(key);
            }
        }
    }

    if let Some(proportional) = fonts.families.get_mut(&egui::FontFamily::Proportional) {
        proportional.splice(0..0, segoe.iter().cloned());
        proportional.extend(fallback.iter().cloned());
    }
    if let Some(monospace) = fonts.families.get_mut(&egui::FontFamily::Monospace) {
        monospace.extend(segoe);
        monospace.extend(fallback);
    }
    apply_korean_fallback_order(fonts, language);
}

#[cfg(all(test, windows))]
mod tests {
    #[test]
    fn switching_locale_reorders_only_korean_fallback() {
        use eframe::egui::{FontDefinitions, FontFamily};

        let mut fonts = FontDefinitions::default();
        let family = FontFamily::Proportional;
        fonts.families.insert(
            family.clone(),
            ["custom", "segoe_ui", "ms_yahei", "yu_gothic", "malgun"]
                .map(str::to_owned)
                .to_vec(),
        );
        super::apply_korean_fallback_order(&mut fonts, "ko-KR");
        assert_eq!(
            fonts.families[&family],
            ["custom", "segoe_ui", "malgun", "ms_yahei", "yu_gothic"]
        );
        super::apply_korean_fallback_order(&mut fonts, "zh-CN");
        assert_eq!(
            fonts.families[&family],
            ["custom", "segoe_ui", "ms_yahei", "yu_gothic", "malgun"]
        );
    }

    #[test]
    fn malgun_uses_symmetric_hinting_without_horizontal_grid_fitting() {
        use eframe::egui::epaint::text::{HintingTarget, SmoothHinting};
        use eframe::egui::FontData;

        let malgun = super::SYSTEM_FONTS
            .iter()
            .find(|face| face.key == "malgun")
            .unwrap();
        let fallback = malgun.hinted(FontData::from_owned(Vec::new()));
        let target = HintingTarget::Smooth(SmoothHinting {
            light: false,
            symmetric_rendering: true,
            preserve_linear_metrics: true,
        });
        assert_eq!(fallback.tweak.hinting, Some(true));
        assert_eq!(fallback.tweak.hinting_target, target);
        assert_eq!(fallback.tweak.subpixel_binning, Some(false));
        for name in ["Malgun Gothic", "맑은 고딕"] {
            let custom = super::hinted_font(Vec::new(), 3, name);
            assert_eq!(custom.tweak.hinting_target, target);
            assert_eq!(custom.index, 3);
        }
        let unrelated = super::hinted_font(Vec::new(), 0, "Other");
        assert_ne!(unrelated.tweak.hinting_target, target);
    }

    #[test]
    fn windows_explorer_faces_use_segoe_metrics_and_korean_fallback() {
        let mut fonts = eframe::egui::FontDefinitions::default();
        super::install_startup_system_fonts(&mut fonts, "ko-KR");
        let proportional = &fonts.families[&eframe::egui::FontFamily::Proportional];
        let primary = if fonts.font_data.contains_key("segoe_ui_variable") {
            "segoe_ui_variable"
        } else {
            "segoe_ui"
        };
        assert_eq!(proportional.first().map(String::as_str), Some(primary));
        assert_eq!(fonts.font_data[primary].tweak.subpixel_binning, Some(true));
        // On Windows images without the Korean font pack, fallback remains optional.
        assert_eq!(
            proportional.iter().any(|name| name == "malgun"),
            fonts.font_data.contains_key("malgun")
        );
    }
}
