// Only an objectively opaque, gamma-space framebuffer can use this shader.
// The atlas alpha contains grayscale coverage so the alpha equation and
// non-Latin glyphs still match the original egui premultiplied blend.
struct FontBlend {
    @location(0) @blend_src(0) color: vec4<f32>,
    @location(0) @blend_src(1) coverage: vec4<f32>,
};

@fragment
fn fs_font_atlas_rgb(in: VertexOutput) -> FontBlend {
    let mask = sample_texture(in);
    var color = in.color * mask;
    if r_locals.dithering == 1 {
        let rgb = dither_interleaved(color.rgb, 256.0, in.position);
        color = vec4<f32>(rgb, color.a);
    }
    // C_out = C_src_premul * RGB_coverage + C_dst * (1 - A_src * RGB_coverage).
    // Preserve the existing alpha blend using color.a, not the RGB coverage.
    var out: FontBlend;
    out.color = color;
    out.coverage = in.color.a * mask;
    return out;
}
