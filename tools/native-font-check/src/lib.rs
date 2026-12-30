extern crate self as eframe;
pub use egui;
#[path="../../../src/ui/fonts/native/raster.rs"]
mod raster;

#[cfg(test)]
mod tests {
    use super::*;
    use egui::epaint::{Fonts,TextOptions,FontColorTransferFunction};
    use egui::{Color32,FontData,FontDefinitions,FontFamily,FontId};
    use std::{sync::Arc,path::PathBuf};
    // All rows retain their original UTF-8 source, glyph positions and widths.
    fn samples() -> [(f32,&'static str);5] {
        [(11.5,"컬 컬 웨 웨"),(12.0,"로컬 디스크 (C:)"),(13.0,"Example CPU 1234X 8-Core"),
         (13.5,"하드웨어 Example CPU (4.19 GHz)"),(14.0,"한 한한 일 일일 1234")]
    }
    fn fonts() -> FontDefinitions {
        let dir=PathBuf::from(std::env::var_os("WINDIR").unwrap()).join("Fonts");
        let mut defs=FontDefinitions::default();
        let latin=std::fs::read(dir.join("SegUIVar.ttf")).expect("system SegUIVar");
        let ko=std::fs::read(dir.join("malgun.ttf")).expect("system Malgun");
        defs.font_data.insert("segoe_ui_variable".into(),Arc::new(FontData::from_owned(latin)));
        defs.font_data.insert("malgun".into(),Arc::new(FontData::from_owned(ko)));
        defs.families.get_mut(&FontFamily::Proportional).unwrap().splice(0..0,["segoe_ui_variable".into(),"malgun".into()]);
        defs
    }
    fn geometry(mut fonts:Fonts,name:&str,dark:bool) -> (Vec<(u32,Vec<(u32,u32)>)>,u64) {
        let mut result=Vec::new();
        let mut coverage=0;
        let dir=PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("out");
        std::fs::create_dir_all(&dir).unwrap();
        for dpi in [1.0,1.25,1.5] {
            let shaped={
                let mut f=fonts.with_pixels_per_point(dpi);
                samples().iter().map(|(size,text)| {
                    f.layout_no_wrap((*text).into(),FontId::proportional(*size),Color32::BLACK)
                }).collect::<Vec<_>>()
            };
            let atlas=fonts.image();
            let (w,h)=((430.0*dpi).ceil() as usize,(150.0*dpi).ceil() as usize);
            let fg=if dark{245u8}else{0u8};
            let bg=if dark{35u8}else{255u8};
            let mut pixels=vec![[bg;3];w*h];
            let mut colored=0usize;
            for (j,g) in shaped.iter().enumerate() {
                assert!(!g.rows.is_empty());
                result.push((g.rect.width().to_bits(),g.rows.iter().flat_map(|r|r.glyphs.iter().map(|x|(x.pos.x.to_bits(),x.advance_width.to_bits()))).collect()));
                let oy=(8.0+j as f32*27.0)*dpi;
                for r in &g.rows {
                    let verts=&r.visuals.mesh.vertices[r.visuals.glyph_vertex_range.clone()];
                    for glyph in verts.chunks_exact(4) {
                        let l=glyph.iter().map(|v|v.uv.x).fold(f32::INFINITY,f32::min) as usize;
                        let rr=glyph.iter().map(|v|v.uv.x).fold(f32::NEG_INFINITY,f32::max) as usize;
                        let t=glyph.iter().map(|v|v.uv.y).fold(f32::INFINITY,f32::min) as usize;
                        let b=glyph.iter().map(|v|v.uv.y).fold(f32::NEG_INFINITY,f32::max) as usize;
                        let dx=((r.pos.x+glyph.iter().map(|v|v.pos.x).fold(f32::INFINITY,f32::min))*dpi+8.0*dpi).round() as usize;
                        let dy=((r.pos.y+glyph.iter().map(|v|v.pos.y).fold(f32::INFINITY,f32::min))*dpi+oy).round() as usize;
                        for y in t..b { for x in l..rr {
                            let [red,green,blue,a]=atlas[(x,y)].to_array();
                            coverage+=u64::from(a);
                            colored+=usize::from(red!=green||green!=blue);
                            let pixel=&mut pixels[(dy+y-t)*w+dx+x-l];
                            for (c,a) in pixel.iter_mut().zip([red,green,blue]) {
                                *c=((*c as u16*(255-a as u16)+fg as u16*a as u16)/255) as u8;
                            }
                        }}
                    }
                }
            }
            println!("{name} dpi={dpi}: RGB mask pixels={colored}");
            write_bmp(&dir.join(format!("{name}-{dpi}.bmp")),w,h,&pixels);
        }
        (result,coverage)
    }
    fn write_bmp(path:&std::path::Path,w:usize,h:usize,pixels:&[[u8;3]]) {
        use std::io::Write as _;
        let stride=(w*3+3)&!3;
        let mut hdr=[0u8;54];
        hdr[..2].copy_from_slice(b"BM");
        hdr[2..6].copy_from_slice(&((54+stride*h)as u32).to_le_bytes());
        hdr[10..14].copy_from_slice(&54u32.to_le_bytes());
        hdr[14..18].copy_from_slice(&40u32.to_le_bytes());
        hdr[18..22].copy_from_slice(&(w as i32).to_le_bytes());
        hdr[22..26].copy_from_slice(&(h as i32).to_le_bytes());
        hdr[26..28].copy_from_slice(&1u16.to_le_bytes());
        hdr[28..30].copy_from_slice(&24u16.to_le_bytes());
        let mut out=std::fs::File::create(path).unwrap();
        out.write_all(&hdr).unwrap();
        let mut row=vec![0u8;stride];
        for src in pixels.chunks_exact(w).rev() {
            for (&rgb,dst) in src.iter().zip(row.chunks_exact_mut(3)){dst.copy_from_slice(&[rgb[2],rgb[1],rgb[0]]);}
            out.write_all(&row).unwrap();
        }
    }
    #[test]
    fn native_light_dark_preserve_full_mixed_layout() {
        let defs=fonts();
        let opts=TextOptions{color_transfer_function:FontColorTransferFunction::Gamma(0.85),..Default::default()};
        let (baseline,original_coverage)=geometry(Fonts::new(opts,defs.clone()),"baseline",false);
        // Enable exact app-side rasterizer in the same production module.
        raster::initialize(0,true,false);
        let (native,light_coverage)=geometry(Fonts::new(opts,defs.clone()),"native-light",false);
        assert_eq!(baseline,native,"Native light layout changed");
        assert_ne!(original_coverage,light_coverage,"Native rendering did not reach the atlas");
        raster::update_theme(true);
        let (native_dark,dark_coverage)=geometry(Fonts::new(opts,defs),"native-dark",true);
        assert_eq!(baseline,native_dark,"Native dark layout changed");
        assert_ne!(original_coverage,dark_coverage,"Native dark rendering did not reach the atlas");
        println!("{} rows unchanged: source coverage={original_coverage}, light={light_coverage}, dark={dark_coverage}",baseline.len());
    }
}
