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
anchor="        let hinting_target = self.tweak.hinting_target.into();"
assert s.count(anchor)==1
s=s.replace(anchor,"        let probe_font_name = &self.name;\n"+anchor)
anchor="        let alloc = *self.glyph_alloc_cache.entry(cache_key).or_insert_with(|| {"
assert s.count(anchor)==1
s=s.replace(anchor,anchor+r'''
            if metrics.location.coords().iter().all(|coord| coord.to_bits() == 0) {
                if let Some(native) = probe_native_alloc(atlas, metrics, glyph_id, bin, probe_font_name) {
                    return native;
                }
            }''')
s+=r'''
// Proof-only opt-in safe application callback. epaint remains unsafe-free.
#[derive(Clone)]
pub struct NativeGlyphMask { pub x:i32,pub y:i32,pub w:usize,pub h:usize,pub alpha:Vec<u8>,pub rgb:Option<Vec<[u8;3]>>,pub apply_gamma:bool }
pub type NativeGlyphRasterizer=fn(&str,u32,f32,f32)->Option<NativeGlyphMask>;
static NATIVE_GLYPH_RASTERIZER:std::sync::OnceLock<NativeGlyphRasterizer>=std::sync::OnceLock::new();
pub fn install_native_glyph_rasterizer(hook:NativeGlyphRasterizer)->bool {
    NATIVE_GLYPH_RASTERIZER.set(hook).is_ok()
}
fn probe_native_alloc(atlas:&mut TextureAtlas,metrics:&StyledMetrics,glyph_id:GlyphId,bin:SubpixelBin,face:&str)->Option<GlyphAllocation> {
    let raster=NATIVE_GLYPH_RASTERIZER.get()?;
    let mask=raster(face,glyph_id.to_u32(),metrics.scale,bin.as_float())?;
    if mask.w==0||mask.h==0 {return Some(GlyphAllocation::default());}
    if mask.w>256 || mask.h>256 || mask.w.checked_mul(mask.h)!=Some(mask.alpha.len()) || mask.rgb.as_ref().is_some_and(|v| v.len()!=mask.alpha.len()) {return None;}
    let (width,height)=(mask.w,mask.h);
    let transfer=atlas.options().color_transfer_function;
    let (pos,image)=atlas.allocate((width,height));
    for y in 0..height {for x in 0..width {
        let i=y*width+x;
        let a=mask.alpha[i];
        let pixel=if let Some(rgb)=mask.rgb.as_ref() {
            let rgb=rgb[i];
            Color32::from_rgba_premultiplied(rgb[0],rgb[1],rgb[2],a)
        } else { Color32::from_white_alpha(a) };
        image[(pos.0+x,pos.1+y)]=if mask.apply_gamma {transfer.to_atlas_color(pixel)}else{pixel};
    }}
    Some(GlyphAllocation{uv_rect:UvRect{
        offset:vec2(mask.x as f32,mask.y as f32)/metrics.pixels_per_point+metrics.y_offset_in_points*Vec2::Y,
        size:vec2(width as f32,height as f32)/metrics.pixels_per_point,
        min:[pos.0 as u16,pos.1 as u16],max:[(pos.0+width) as u16,(pos.1+height) as u16]
    }})
}
'''
f.write_text(s,encoding="utf-8")
mod=dst/"src"/"text"/"mod.rs"
mod.write_text(mod.read_text(encoding="utf-8")+"\npub use font::{NativeGlyphMask,NativeGlyphRasterizer,install_native_glyph_rasterizer};\n",encoding="utf-8")
toml=folder/"Cargo.toml"; t=toml.read_text(encoding="utf-8")
if "[patch.crates-io]" not in t:
    toml.write_text(t+'\n[patch.crates-io]\nepaint={path=".work/epaint"}\n',encoding='utf-8')
