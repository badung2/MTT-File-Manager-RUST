// The reserved atlas stores normal white coverage and (on supported Windows
// renderers) native RGB coverage. Its alpha always stores exact grayscale.
// User images and other textures continue through egui.wgsl unchanged.
fn font_color_gamma(in: VertexOutput) -> vec4<f32> {
    let alpha = sample_texture(in).a;
    var out_color_gamma = in.color * vec4<f32>(alpha);
    if r_locals.dithering == 1 {
        let rgb = dither_interleaved(out_color_gamma.rgb, 256.0, in.position);
        out_color_gamma = vec4<f32>(rgb, out_color_gamma.a);
    }
    return out_color_gamma;
}

@fragment
fn fs_font_atlas_gray_gamma(in: VertexOutput) -> @location(0) vec4<f32> {
    return font_color_gamma(in);
}

@fragment
fn fs_font_atlas_gray_linear(in: VertexOutput) -> @location(0) vec4<f32> {
    let color = font_color_gamma(in);
    return vec4<f32>(linear_from_gamma_rgb(color.rgb), color.a);
}
