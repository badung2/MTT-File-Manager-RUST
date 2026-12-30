mod fixed_fork {
    mod egui {
        pub use epaint::text::{FontData, FontTweak};
        pub use epaint;
    }
    include!("fixed_fork_functions.rs");
}
use epaint::{Color32, FontColorTransferFunction, FontId, TextOptions};
use epaint::text::{FontData, FontDefinitions, FontFamily, Fonts, FontTweak, HintingTarget, SmoothHinting};
use std::{fs, io::{self, Write}, path::Path, sync::Arc};

fn main() {
    let font_dir = std::env::args_os().nth(1).expect("system font directory");
    let font_dir = Path::new(&font_dir);
    let malgun = fs::read(font_dir.join("malgun.ttf")).expect("Malgun Gothic missing");
    let (segoe, segoe_name) = ["SegUIVar.ttf", "segoeui.ttf"]
        .iter().find_map(|name| fs::read(font_dir.join(name)).ok().map(|bytes| (bytes, name)))
        .expect("Segoe UI missing");
    println!("System fonts: {segoe_name}, malgun.ttf");
    let out = Path::new("out");
    fs::create_dir_all(out).unwrap();

    for (name, hinted, light, sym, linear, gamma, segoe_snap) in [
        ("shipped", true, false, false, false, 0.85, false),
        ("symmetric", true, false, true, false, 0.85, false),
        ("standard", true, false, true, true, 0.85, false),
        ("vertical-only", true, true, true, true, 0.85, false),
        ("unhinted", false, false, false, false, 0.85, false),
        ("fixed-source", true, false, true, true, 0.85, false),
        ("segoe-grid", true, false, false, false, 0.85, true),
    ] {
        let mut defs = FontDefinitions::default();
        defs.font_data.insert("win-latin".into(), Arc::new(FontData::from_owned(segoe.clone()).tweak(FontTweak {
            hinting: Some(true),
            hinting_target: HintingTarget::Smooth(SmoothHinting {
                light: false,
                symmetric_rendering: segoe_snap,
                preserve_linear_metrics: !segoe_snap,
            }),
            subpixel_binning: Some(!segoe_snap),
            ..Default::default()
        })));
        defs.font_data.insert("win-ko".into(), Arc::new(FontData::from_owned(malgun.clone()).tweak(FontTweak {
            hinting: Some(hinted),
            hinting_target: HintingTarget::Smooth(SmoothHinting {
                light, symmetric_rendering: sym, preserve_linear_metrics: linear,
            }),
            subpixel_binning: Some(false),
            ..Default::default()
        })));
        if name == "fixed-source" {
            let fixed = fixed_fork::with_hinting(FontData::from_owned(malgun.clone()), false, true);
            for label in ["Malgun Gothic", "맑은 고딕"] {
                let selected = fixed_fork::hinted_font(malgun.clone(), 0, label);
                assert_eq!(selected.tweak, fixed.tweak);
            }
            defs.font_data.insert("win-ko".into(), Arc::new(fixed));
        }
        defs.families.get_mut(&FontFamily::Proportional).unwrap()
            .splice(0..0, ["win-latin".into(), "win-ko".into()]);
        let mut fonts = Fonts::new(TextOptions {
            color_transfer_function: FontColorTransferFunction::Gamma(gamma),
            ..Default::default()
        }, defs);
        let snippets = [
            (14.0, "인터페이스 글꼴"),
            (12.5, "Windows에 설치된 글꼴을 사용합니다. 새 글꼴 설치 후 앱을 다시 시작하세요."),
            (12.5, "이 글꼴의 글자 크기 · 넓이 · 길이 · 높이 · ㅣ· ㅏ· 밝기"),
            (12.5, "글꼴마다 별도로 저장됩니다. 아이콘이나 문서 크기는 바뀌지 않습니다."),
            (13.0, "Nexon  Program Files  파일명 한글  I l i  12345"),
        ];
        for dpi in [1.0_f32, 1.25, 1.5] {
            let id = FontId::proportional(12.5);
            assert!(fonts.has_glyphs(&id, "인터페이스 글꼴을 사용합니다"));
            let mut render = fonts.with_pixels_per_point(dpi);
            let shaped = snippets.iter().map(|&(size, text)| {
                render.layout_no_wrap(text.into(), FontId::proportional(size), Color32::BLACK)
            }).collect::<Vec<_>>();
            let (w, h) = ((700.0 * dpi).ceil() as usize, (145.0 * dpi).ceil() as usize);
            let mut pixels = vec![255u8; w*h];
            let atlas = fonts.image();
            for (i, galley) in shaped.iter().enumerate() {
                let origin_y = (8.0 + i as f32*25.0)*dpi;
                let mut coverage = 0u64;
                let mut weak = 0usize;
                let mut full = 0usize;
                for row in &galley.rows {
                    let verts = &row.visuals.mesh.vertices[row.visuals.glyph_vertex_range.clone()];
                    assert_eq!(verts.len()%4, 0);
                    for glyph in verts.chunks_exact(4) {
                        let left = glyph.iter().map(|v| v.uv.x).fold(f32::INFINITY,f32::min) as usize;
                        let right = glyph.iter().map(|v| v.uv.x).fold(f32::NEG_INFINITY,f32::max) as usize;
                        let top = glyph.iter().map(|v| v.uv.y).fold(f32::INFINITY,f32::min) as usize;
                        let bottom = glyph.iter().map(|v| v.uv.y).fold(f32::NEG_INFINITY,f32::max) as usize;
                        let dx = ((row.pos.x+glyph.iter().map(|v|v.pos.x).fold(f32::INFINITY,f32::min))*dpi+8.0*dpi).round() as usize;
                        let dy = ((row.pos.y+glyph.iter().map(|v|v.pos.y).fold(f32::INFINITY,f32::min))*dpi+origin_y).round() as usize;
                        for y in top..bottom {
                            for x in left..right {
                                let a = atlas[(x,y)].a();
                                coverage += a as u64;
                                weak += usize::from((1..128).contains(&a));
                                full += usize::from(a == 255);
                                let p = &mut pixels[(dy+y-top)*w+dx+x-left];
                                *p = (*p as u16 * (255-a as u16) / 255) as u8;
                            }
                        }
                    }
                }
                println!("{name} dpi={dpi} row={i} width={:.1} coverage={coverage} faint={weak} solid={full}", galley.rect.width());
            }
            write_bmp(&out.join(format!("{name}-{dpi}.bmp")), w, h, &pixels).unwrap();
        }
    }
}

fn write_bmp(path: &Path, width: usize, height: usize, pixels: &[u8]) -> io::Result<()> {
    let stride = (width*3+3)&!3;
    let mut bmp = vec![0u8; 54];
    bmp[0..2].copy_from_slice(b"BM");
    bmp[2..6].copy_from_slice(&((54+stride*height) as u32).to_le_bytes());
    bmp[10..14].copy_from_slice(&54u32.to_le_bytes());
    bmp[14..18].copy_from_slice(&40u32.to_le_bytes());
    bmp[18..22].copy_from_slice(&(width as i32).to_le_bytes());
    bmp[22..26].copy_from_slice(&(height as i32).to_le_bytes());
    bmp[26..28].copy_from_slice(&1u16.to_le_bytes());
    bmp[28..30].copy_from_slice(&24u16.to_le_bytes());
    let mut file = fs::File::create(path)?;
    file.write_all(&bmp)?;
    let mut row = vec![0u8; stride];
    for src in pixels.chunks_exact(width).rev() {
        for (&c, dst) in src.iter().zip(row.chunks_exact_mut(3)) { dst.fill(c); }
        file.write_all(&row)?;
    }
    Ok(())
}
