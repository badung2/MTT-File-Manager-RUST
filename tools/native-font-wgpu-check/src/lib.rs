//! Standalone GPU shader/pixel test, no MTT app build or desktop capture.
#[cfg(all(test, target_os = "windows"))]
mod tests {
    use egui_wgpu::{Callback, CallbackResources, CallbackTrait, RenderState, RendererOptions,
        ScreenDescriptor, WgpuConfiguration, WgpuSetupCreateNew, WgpuSetupExisting};
    use epaint::{Color32, ColorImage, ClippedPrimitive, ImageDelta, Mesh, PaintCallbackInfo,
        Primitive, TextureId, emath::{pos2, Rect}, textures::TextureOptions};
    use std::{sync::mpsc, time::Duration};

    const WIDTH: u32 = 64;
    const HEIGHT: u32 = 8;
    const COVERAGE: [u8; 4] = [220, 40, 120, 96];
    const GRAY: [u8; 4] = [110, 110, 110, 110];
    const INK: [u8; 4] = [90, 60, 40, 128];
    const IMAGE: [u8; 4] = [48, 28, 64, 112];

    fn color(c: [u8; 4]) -> Color32 {
        Color32::from_rgba_premultiplied(c[0], c[1], c[2], c[3])
    }

    fn mesh(x: u32, tex: TextureId, sample: f32, clip: Rect) -> ClippedPrimitive {
        let mut mesh = Mesh::with_texture(tex);
        let rect = Rect::from_min_max(pos2(x as f32, 0.0), pos2((x + 8) as f32, HEIGHT as f32));
        let uv = Rect::from_min_max(pos2(sample, 0.5), pos2(sample, 0.5));
        mesh.add_rect_with_uv(rect, uv, color(INK));
        ClippedPrimitive { clip_rect: clip, primitive: Primitive::Mesh(mesh) }
    }

    struct ResetProbe;
    impl CallbackTrait for ResetProbe {
        fn paint(&self, _info: PaintCallbackInfo, pass: &mut wgpu::RenderPass<'static>,
            _resources: &CallbackResources) {
            // A callback may replace the viewport and scissor. The next mesh
            // must restore the ordinary full-screen viewport and its own clip.
            pass.set_viewport(0.0, 0.0, 1.0, 1.0, 0.0, 1.0);
            pass.set_scissor_rect(0, 0, 1, 1);
        }
    }

    fn expected(mask: [u8; 4], dst: [u8; 4], rgb_blend: bool) -> [u8; 4] {
        let v = INK.map(|n| f64::from(n) / 255.0);
        let m = mask.map(|n| f64::from(n) / 255.0);
        let d = dst.map(|n| f64::from(n) / 255.0);
        let alpha = v[3] * m[3];
        let to_u8 = |n: f64| (n.clamp(0.0, 1.0) * 255.0).round() as u8;
        let mut output = [0; 4];
        for c in 0..3 {
            let dst_factor = if rgb_blend { 1.0 - v[3] * m[c] } else { 1.0 - alpha };
            output[c] = to_u8(v[c] * m[c] + d[c] * dst_factor);
        }
        output[3] = to_u8(alpha * (1.0 - d[3]) + d[3]);
        output
    }

    fn frame(state: &RenderState, opaque: bool, dst: [u8; 4], old_api: bool) -> Vec<u8> {
        let device = &state.device;
        let queue = &state.queue;
        let mut renderer = state.renderer.write();
        let atlas = ImageDelta::full(ColorImage::new([3,1], vec![
            Color32::WHITE, color(GRAY), color(COVERAGE)
        ]), TextureOptions::NEAREST);
        let image = ImageDelta::full(ColorImage::new([1,1], vec![color(IMAGE)]), TextureOptions::NEAREST);
        renderer.update_texture(device, queue, TextureId::Managed(0), &atlas);
        renderer.update_texture(device, queue, TextureId::Managed(1), &image);
        let full = Rect::from_min_max(pos2(0.0, 0.0), pos2(WIDTH as f32, HEIGHT as f32));
        let epaint::Shape::Callback(callback) = Callback::new_paint_callback(
            Rect::from_min_max(pos2(24.0,0.0),pos2(32.0,HEIGHT as f32)), ResetProbe)
        else { unreachable!() };
        let primitives = [
            mesh(0,  TextureId::Managed(0), 2.5/3.0, full),
            mesh(8,  TextureId::Managed(0), 1.5/3.0, full),
            mesh(16, TextureId::Managed(1), 0.5, full),
            ClippedPrimitive { clip_rect: full, primitive: Primitive::Callback(callback) },
            mesh(32, TextureId::Managed(0), 2.5/3.0, full),
            mesh(40, TextureId::Managed(0), 2.5/3.0, Rect::from_min_max(pos2(40.0,0.0),pos2(40.0,0.0))),
            mesh(48, TextureId::Managed(1), 0.5, full),
            mesh(56, TextureId::Managed(0), 0.5/3.0, full),
        ];
        let target = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("native font proof"),
            size: wgpu::Extent3d { width: WIDTH, height: HEIGHT, depth_or_array_layers: 1 },
            mip_level_count: 1, sample_count: 1, dimension: wgpu::TextureDimension::D2,
            format: state.target_format,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
        });
        assert_eq!(state.target_format, wgpu::TextureFormat::Rgba8Unorm);
        let buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("native font pixel readback"), size: u64::from(WIDTH * HEIGHT * 4),
            usage: wgpu::BufferUsages::MAP_READ | wgpu::BufferUsages::COPY_DST, mapped_at_creation: false,
        });
        let mut encoder = device.create_command_encoder(&wgpu::CommandEncoderDescriptor { label: Some("proof") });
        let screen = ScreenDescriptor { size_in_pixels: [WIDTH,HEIGHT], pixels_per_point: 1.0 };
        let commands = renderer.update_buffers(device, queue, &mut encoder, &primitives, &screen);
        {
            let view = target.create_view(&Default::default());
            let d = dst.map(|n| f64::from(n)/255.0);
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &view, resolve_target: None, depth_slice: None,
                    ops: wgpu::Operations { load: wgpu::LoadOp::Clear(wgpu::Color {
                        r: d[0], g: d[1], b: d[2], a: d[3],
                    }), store: wgpu::StoreOp::Store },
                })], ..Default::default()
            }).forget_lifetime();
            if old_api {
                renderer.render(&mut pass, &primitives, &screen);
            } else {
                renderer.render_with_opaque_font_atlas(&mut pass, &primitives, &screen, opaque);
            }
        }
        encoder.copy_texture_to_buffer(target.as_image_copy(), wgpu::TexelCopyBufferInfo {
            buffer: &buffer,
            layout: wgpu::TexelCopyBufferLayout { bytes_per_row: Some(WIDTH * 4),
                rows_per_image: Some(HEIGHT), offset: 0 },
        }, target.size());
        let submission = queue.submit(commands.into_iter().chain([encoder.finish()]));
        let (tx, rx) = mpsc::sync_channel(1);
        buffer.slice(..).map_async(wgpu::MapMode::Read, move |result| { let _ = tx.send(result); });
        assert!(device.poll(wgpu::PollType::Wait { submission_index: Some(submission),
            timeout: Some(Duration::from_secs(20)) }).unwrap().wait_finished());
        rx.recv_timeout(Duration::from_secs(20)).unwrap().unwrap();
        let pixels = buffer.slice(..).get_mapped_range().to_vec();
        buffer.unmap();
        pixels
    }

    fn assert_pixel(pixels: &[u8], x: usize, want: [u8;4]) {
        let index = (4 * WIDTH as usize + x) * 4;
        let actual = &pixels[index..index+4];
        for (a,b) in actual.iter().zip(want) {
            assert!(a.abs_diff(b) <= 1, "at x={x}, got {actual:?}, expected {want:?}");
        }
        println!("pixel x={x}: {actual:?}, expected {want:?}");
    }

    fn open_state(request_rgb: bool) -> RenderState {
        let mut setup = WgpuSetupCreateNew::without_display_handle();
        setup.instance_descriptor.backends = wgpu::Backends::DX12;
        let config = WgpuConfiguration { wgpu_setup: setup.into(), ..Default::default() };
        let instance = pollster::block_on(config.wgpu_setup.new_instance());
        let config = if request_rgb {
            config
        } else {
            // Exercise the unsupported-feature path even on a capable adapter.
            let adapter = pollster::block_on(instance.request_adapter(&Default::default())).unwrap();
            let (device,queue) = pollster::block_on(adapter.request_device(&Default::default())).unwrap();
            assert!(!device.features().contains(wgpu::Features::DUAL_SOURCE_BLENDING));
            WgpuConfiguration {
                wgpu_setup: WgpuSetupExisting { instance: instance.clone(), adapter, device, queue }.into(),
                ..Default::default()
            }
        };
        pollster::block_on(RenderState::create(
            &config, &instance, None, RendererOptions::PREDICTABLE,
        )).expect("DX12 adapter or WARP is required: no false-pass without GPU")
    }

    #[test]
    fn native_windows_atlas_blends_rgb_only_on_opaque_presentation() {
        let state = open_state(true);
        let feature = state.device.features().contains(wgpu::Features::DUAL_SOURCE_BLENDING);
        assert_eq!(state.renderer.read().supports_rgb_font_atlas(), feature);
        assert_eq!(feature, state.adapter.features().contains(wgpu::Features::DUAL_SOURCE_BLENDING));
        println!("Adapter: {:?}; DUAL_SOURCE_BLENDING={feature}", state.adapter.get_info());
        for (opaque,dst) in [(true, [240,230,220,255]),(true,[30,40,50,255]),
            (false,[25,45,65,128])] {
            let pixels = frame(&state, opaque, dst, false);
            let rgb = opaque && feature;
            let font = if rgb { COVERAGE } else { [COVERAGE[3];4] };
            assert_pixel(&pixels, 4, expected(font,dst,rgb));
            assert_pixel(&pixels, 12, expected(GRAY,dst,false));
            assert_pixel(&pixels, 20, expected(IMAGE,dst,false));
            assert_pixel(&pixels, 28, dst);
            assert_pixel(&pixels, 36, expected(font,dst,rgb));
            assert_pixel(&pixels, 44, dst);
            assert_pixel(&pixels, 52, expected(IMAGE,dst,false));
            assert_pixel(&pixels, 60, expected([255;4],dst,false));
        }
        // Legacy API must continue to draw exact grayscale even on an RGB device.
        let dst = [240,230,220,255];
        let legacy = frame(&state, true, dst, true);
        assert_pixel(&legacy, 4, expected([COVERAGE[3];4],dst,false));
        assert_pixel(&legacy, 20, expected(IMAGE,dst,false));
        if !feature {
            println!("RGB pipeline untested: adapter does not expose dual-source blending. Gray PASS.");
        }
        drop(state);
        let no_rgb = open_state(false);
        assert!(!no_rgb.renderer.read().supports_rgb_font_atlas());
        let pixels = frame(&no_rgb, true, dst, false);
        assert_pixel(&pixels, 4, expected([COVERAGE[3];4],dst,false));
        assert_pixel(&pixels, 20, expected(IMAGE,dst,false));
        println!("Feature-disabled device: grayscale and ordinary images PASS");
    }
}
