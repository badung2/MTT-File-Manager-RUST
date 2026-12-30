use epaint::{Color32, FontColorTransferFunction, FontId, TextOptions};
use epaint::text::{FontData, FontDefinitions, FontFamily, Fonts, FontTweak, HintingTarget, SmoothHinting};
use std::{fs, io::{self, Write}, path::Path, sync::Arc, time::Instant};


#[repr(C)]
struct ProbeMask { x:i32,y:i32,w:i32,h:i32 }
unsafe extern "C" { fn probe_native_glyph(font:i32,glyph:u32,size:f32,frac:f32,mode:i32,out:*mut ProbeMask,alpha:*mut u8,rgb:*mut u8,capacity:i32)->i32; }
fn native_mask(face:&str,glyph:u32,size:f32,frac:f32)->Option<epaint::text::NativeGlyphMask> {
    let id=match face {"win-latin"=>0, "win-ko"=>1, _=>return None};
    let mode=std::env::var("MTT_ATLAS_MODE").ok()?;
    let rendering_mode=match mode.as_str(){ "native-natural"=>1,"native-gdi-natural"=>2,"native-gdi-classic"=>3,_=>0 };
    let mut mask=ProbeMask{x:0,y:0,w:0,h:0};
    let mut buf=vec![0u8;65536];
    let mut rgb=if mode=="native-rgb" && id==0 {Some(vec![[0u8;3];65536])}else{None};
    // Caller owns the buffer and native code validates its dimensions; no borrowed pointers retained.
    if unsafe {probe_native_glyph(id,glyph,size,frac,rendering_mode,&mut mask,buf.as_mut_ptr(),rgb.as_mut().map_or(std::ptr::null_mut(),|v|v.as_mut_ptr().cast::<u8>()),buf.len() as i32)}!=1 {
        eprintln!("native-miss face={face} glyph={glyph}");
        return None
    }
    if mask.w<0||mask.h<0||mask.w as usize*mask.h as usize>buf.len(){return None;}
    let (width,height)=(mask.w as usize,mask.h as usize);
    buf.truncate(width*height);
    if let Some(rgb)=rgb.as_mut(){rgb.truncate(width*height);}
    Some(epaint::text::NativeGlyphMask{x:mask.x,y:mask.y,w:width,h:height,alpha:buf,rgb,apply_gamma:mode=="native-gamma"})
}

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

    let name = std::env::var("MTT_ATLAS_MODE").unwrap_or_else(|_|"baseline".to_string());
    if name!="baseline" {
        assert!(epaint::text::install_native_glyph_rasterizer(native_mask));
    }
    let (hinted,light,sym,linear,gamma,segoe_snap)=(true,false,true,true,0.85,false);
    {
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
        defs.families.get_mut(&FontFamily::Proportional).unwrap()
            .splice(0..0, ["win-latin".into(), "win-ko".into()]);
        let mut fonts = Fonts::new(TextOptions {
            color_transfer_function: FontColorTransferFunction::Gamma(gamma),
            ..Default::default()
        }, defs);
        let mut snippets = Vec::new();
        for size in [11.5,12.0,13.0,13.5,14.0] {
            for text in [
                "컬 컬 컬  웨 웨 웨",
                "로컬 디스크  하드웨어  프로세서",
                "Example CPU 1234X 8-Core Processor (4.19 GHz)",
                "한 한한 한 한한한  ㅣㅣㅣ  일일일  하하하",
                "IIII llll iiiii oooo rn rn 12345",
            ] { snippets.push((size,text)); }
        }
        for dpi in [1.0_f32, 1.25, 1.5] {
            let id = FontId::proportional(12.5);
            assert!(fonts.has_glyphs(&id, "인터페이스 글꼴을 사용합니다"));
            let mut render = fonts.with_pixels_per_point(dpi);
            let cold_start=Instant::now();
            let shaped = snippets.iter().map(|&(size, text)| {
                render.layout_no_wrap(text.into(), FontId::proportional(size), Color32::BLACK)
            }).collect::<Vec<_>>();
            println!("{name} dpi={dpi} cold-us={}",cold_start.elapsed().as_micros());
            let warm_start=Instant::now();
            for _ in 0..100 { for &(size,text) in &snippets { std::hint::black_box(render.layout_no_wrap(text.into(),FontId::proportional(size),Color32::BLACK)); }}
            println!("{name} dpi={dpi} warm-us-all={}",warm_start.elapsed().as_micros());
            let (w, h) = ((700.0 * dpi).ceil() as usize, ((25.0*snippets.len() as f32 + 20.0) * dpi).ceil() as usize);
            let mut pixels = vec![[255u8;3]; w*h];
            let mut fallback = pixels.clone();
            let mut dark = vec![[35u8;3]; w*h];
            let mut selected=vec![[204u8,228,247];w*h];
            let mut colored_pixels=0usize;
            let atlas = fonts.image();
            for (i, galley) in shaped.iter().enumerate() {
                let origin_y = (8.0 + i as f32*25.0)*dpi;
                let mut coverage = 0u64;
                let mut weak = 0usize;
                let mut full = 0usize;
                for row in &galley.rows {
                    let verts = &row.visuals.mesh.vertices[row.visuals.glyph_vertex_range.clone()];
                    assert_eq!(verts.len()%4, 0);
                    for (glyph_idx,glyph) in verts.chunks_exact(4).enumerate() {
                        let left = glyph.iter().map(|v| v.uv.x).fold(f32::INFINITY,f32::min) as usize;
                        let right = glyph.iter().map(|v| v.uv.x).fold(f32::NEG_INFINITY,f32::max) as usize;
                        let top = glyph.iter().map(|v| v.uv.y).fold(f32::INFINITY,f32::min) as usize;
                        let bottom = glyph.iter().map(|v| v.uv.y).fold(f32::NEG_INFINITY,f32::max) as usize;
                        let dx = ((row.pos.x+glyph.iter().map(|v|v.pos.x).fold(f32::INFINITY,f32::min))*dpi+8.0*dpi).round() as usize;
                        let dy = ((row.pos.y+glyph.iter().map(|v|v.pos.y).fold(f32::INFINITY,f32::min))*dpi+origin_y).round() as usize;
                        let mut glyph_cov=0u64;
                        let mut col_cov=vec![0u64;right-left];
                        for y in top..bottom {
                            for x in left..right {
                                let [r,g,b,a] = atlas[(x,y)].to_array();
                                let rgb=[r,g,b];
                                colored_pixels+=usize::from(r!=g||g!=b);
                                coverage += a as u64;
                                glyph_cov += a as u64;
                                col_cov[x-left] += a as u64;
                                weak += usize::from((1..128).contains(&a));
                                full += usize::from(a == 255);
                                let k=(dy+y-top)*w+dx+x-left;
                                for c in 0..3 {
                                    let p=&mut pixels[k][c];
                                    *p=(*p as u16*(255-rgb[c] as u16)/255) as u8;
                                    let p=&mut fallback[k][c];
                                    *p=(*p as u16*(255-a as u16)/255) as u8;
                                    let p=&mut dark[k][c];
                                    *p=((*p as u16*(255-rgb[c] as u16)+245*rgb[c] as u16)/255) as u8;
                                    let p=&mut selected[k][c];
                                    *p=(*p as u16*(255-rgb[c] as u16)/255) as u8;
                                }
                            }
                        }
                        if i%5==0 {println!("{name} dpi={dpi} row={i} glyph={glyph_idx} size={}x{} alpha={glyph_cov} columns={col_cov:?}",right-left,bottom-top);}
                    }
                }
                println!("{name} dpi={dpi} row={i} width={:.6} advance={:?} coverage={coverage} faint={weak} solid={full}", galley.rect.width(),galley.rows.iter().flat_map(|r|r.glyphs.iter().map(|g| (g.pos.x.to_bits(),g.advance_width.to_bits()))).collect::<Vec<_>>());
            }
            println!("{name} dpi={dpi} colored_pixels={colored_pixels}");
            assert_eq!(colored_pixels>0,name=="native-rgb");
            write_bmp(&out.join(format!("{name}-{dpi}.bmp")), w, h, &pixels).unwrap();
            if name=="native-rgb" {
                write_bmp(&out.join(format!("{name}-gray-fallback-{dpi}.bmp")), w, h, &fallback).unwrap();
                write_bmp(&out.join(format!("{name}-dark-{dpi}.bmp")), w, h, &dark).unwrap();
                write_bmp(&out.join(format!("{name}-selected-{dpi}.bmp")), w, h, &selected).unwrap();
            }
        }
    }
}

fn write_bmp(path: &Path, width: usize, height: usize, pixels: &[[u8;3]]) -> io::Result<()> {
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
        for (&rgb, dst) in src.iter().zip(row.chunks_exact_mut(3)) { dst.copy_from_slice(&[rgb[2],rgb[1],rgb[0]]); }
        file.write_all(&row)?;
    }
    Ok(())
}
