from pathlib import Path
import os, shutil
folder=Path(__file__).parent
cargo=Path(os.environ.get("CARGO_HOME",Path.home()/".cargo"))
candidates=list((cargo/"registry"/"src").glob("*/epaint-0.35.0"))
assert len(candidates)==1,candidates
dst=folder/".work"/"epaint"
shutil.copytree(candidates[0],dst,dirs_exist_ok=True)
f=dst/"src"/"text"/"font.rs"
s=f.read_text(encoding="utf-8")
snippet=r'''
        let native_face = match self.name.as_str() { "win-latin" => Some(0), "win-ko" => Some(1), _=>None };
'''
# Native call on cache miss only; unchanged shaped glyph position and layout.
anchor="        let hinting_target = self.tweak.hinting_target.into();"
assert s.count(anchor)==1
s=s.replace(anchor,snippet+anchor)
anchor="        let alloc = *self.glyph_alloc_cache.entry(cache_key).or_insert_with(|| {"
assert s.count(anchor)==1
s=s.replace(anchor,anchor+r'''
            let mode = std::env::var("MTT_ATLAS_MODE").unwrap_or_default();
            if !mode.is_empty() && metrics.location.coords().iter().all(|coord| coord.to_bits() == 0) {
                if let Some(face) = native_face {
                    if let Some(native) = probe_native_alloc(atlas, metrics, glyph_id, bin, face, &mode) {
                        return native;
                    }
                    eprintln!("native-miss face={face} glyph={glyph_id:?}");
                }
            }''')
s+=r'''
// MTT proof-only bridge: pure alpha; original shaping, cache key and row geometry.
#[repr(C)]
struct ProbeMask { x:i32,y:i32,w:i32,h:i32 }
unsafe extern "C" { fn probe_native_glyph(font:i32,glyph:u32,size:f32,frac:f32,mode:i32,out:*mut ProbeMask,alpha:*mut u8,capacity:i32)->i32; }
fn probe_native_alloc(atlas:&mut TextureAtlas,metrics:&StyledMetrics,glyph_id:GlyphId,bin:SubpixelBin,face:i32,mode:&str)->Option<GlyphAllocation> {
    let rendering_mode = match mode { "native-natural" => 1, "native-gdi-natural" => 2, "native-gdi-classic" => 3, _ => 0 };
    let apply_gamma=mode=="native-gamma";
    let mut mask=ProbeMask{x:0,y:0,w:0,h:0};
    let mut buf=vec![0u8;65536];
    if unsafe { probe_native_glyph(face,glyph_id.to_u32(),metrics.scale,bin.as_float(),rendering_mode,&mut mask,buf.as_mut_ptr(),buf.len() as i32) }!=1 {return None;}
    if mask.w==0||mask.h==0 {return Some(GlyphAllocation::default());}
    if mask.w<0||mask.h<0||mask.w*mask.h>buf.len() as i32 {return None;}
    let (width,height)=(mask.w as usize,mask.h as usize);
    let transfer=atlas.options().color_transfer_function;
    let (pos,image)=atlas.allocate((width,height));
    for y in 0..height {for x in 0..width {
        let pixel=Color32::from_white_alpha(buf[y*width+x]);
        image[(pos.0+x,pos.1+y)]=if apply_gamma {transfer.to_atlas_color(pixel)}else{pixel};
    }}
    Some(GlyphAllocation{uv_rect:UvRect{
        offset:vec2(mask.x as f32,mask.y as f32)/metrics.pixels_per_point+metrics.y_offset_in_points*Vec2::Y,
        size:vec2(width as f32,height as f32)/metrics.pixels_per_point,
        min:[pos.0 as u16,pos.1 as u16],max:[(pos.0+width) as u16,(pos.1+height) as u16]
    }})
}
'''
# FontFace default normalized coordinates may be an array of zeros; F2Dot14 .to_bits confirmed via font-types API.
f.write_text(s,encoding="utf-8")
toml=folder/"Cargo.toml"; t=toml.read_text()
if "[patch.crates-io]" not in t:
    toml.write_text(t+'\n[patch.crates-io]\nepaint={path=".work/epaint"}\n')
