use super::RendererOptions;

pub(super) fn create(
    device: &wgpu::Device,
    layout: &wgpu::PipelineLayout,
    format: wgpu::TextureFormat,
    options: RendererOptions,
) -> wgpu::RenderPipeline {
    profiling::scope!("create_render_pipeline");
    create_pipeline(device, layout, format, options, Kind::Image)
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Kind {
    /// Standard egui shader; user images must never use font coverage.
    Image,
    GrayAtlas,
    RgbAtlas,
}

/// The RGB shader is not even compiled on a device without the optional
/// dual-source blending feature, or for unsupported framebuffer formats.
pub(super) fn supports_rgb_atlas(
    device: &wgpu::Device,
    format: wgpu::TextureFormat,
    options: RendererOptions,
) -> bool {
    cfg!(target_os = "windows")
        && matches!(
            format,
            wgpu::TextureFormat::Rgba8Unorm | wgpu::TextureFormat::Bgra8Unorm
        )
        && options.msaa_samples <= 1
        && device.features().contains(wgpu::Features::DUAL_SOURCE_BLENDING)
}

pub(super) fn create_pipeline(
    device: &wgpu::Device,
    layout: &wgpu::PipelineLayout,
    format: wgpu::TextureFormat,
    options: RendererOptions,
    kind: Kind,
) -> wgpu::RenderPipeline {
    let (source, entry_point, label) = match kind {
        Kind::Image => (
            concat!(include_str!("../egui_common.wgsl"), include_str!("../egui.wgsl")),
            if format.is_srgb() {
                "fs_main_linear_framebuffer"
            } else {
                "fs_main_gamma_framebuffer"
            },
            "egui_pipeline",
        ),
        Kind::GrayAtlas => (
            concat!(
                include_str!("../egui_common.wgsl"),
                include_str!("../egui_font_atlas_gray.wgsl")
            ),
            if format.is_srgb() {
                "fs_font_atlas_gray_linear"
            } else {
                "fs_font_atlas_gray_gamma"
            },
            "egui_font_atlas_gray",
        ),
        Kind::RgbAtlas => (
            // Naga requires its enable directive before declarations. Keep
            // unrelated fragment entry points out of the dual-source module.
            concat!(
                "enable dual_source_blending;\n",
                include_str!("../egui_common.wgsl"),
                include_str!("../egui_font_atlas_rgb.wgsl")
            ),
            "fs_font_atlas_rgb",
            "egui_font_atlas_rgb",
        ),
    };
    let shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
        label: Some(label),
        source: wgpu::ShaderSource::Wgsl(source.into()),
    });
    if kind == Kind::Image && format.is_srgb() {
        log::warn!(
            "Detected a linear (sRGBA aware) framebuffer {format:?}. egui prefers Rgba8Unorm or Bgra8Unorm"
        );
    }
    let blend = wgpu::BlendState {
        color: wgpu::BlendComponent {
            src_factor: wgpu::BlendFactor::One,
            dst_factor: if kind == Kind::RgbAtlas {
                wgpu::BlendFactor::OneMinusSrc1
            } else {
                wgpu::BlendFactor::OneMinusSrcAlpha
            },
            operation: wgpu::BlendOperation::Add,
        },
        alpha: wgpu::BlendComponent {
            src_factor: wgpu::BlendFactor::OneMinusDstAlpha,
            dst_factor: wgpu::BlendFactor::One,
            operation: wgpu::BlendOperation::Add,
        },
    };
    device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
        label: Some(label),
        layout: Some(layout),
        vertex: wgpu::VertexState {
            entry_point: Some("vs_main"),
            module: &shader,
            buffers: &[wgpu::VertexBufferLayout {
                array_stride: std::mem::size_of::<epaint::Vertex>() as u64,
                step_mode: wgpu::VertexStepMode::Vertex,
                attributes: &wgpu::vertex_attr_array![0 => Float32x2, 1 => Float32x2, 2 => Uint32],
            }],
            compilation_options: Default::default(),
        },
        primitive: wgpu::PrimitiveState::default(),
        depth_stencil: options
            .depth_stencil_format
            .map(|format| wgpu::DepthStencilState {
                format,
                depth_write_enabled: Some(false),
                depth_compare: Some(wgpu::CompareFunction::Always),
                stencil: wgpu::StencilState::default(),
                bias: wgpu::DepthBiasState::default(),
            }),
        multisample: wgpu::MultisampleState {
            count: options.msaa_samples.max(1),
            ..Default::default()
        },
        fragment: Some(wgpu::FragmentState {
            module: &shader,
            entry_point: Some(entry_point),
            targets: &[Some(wgpu::ColorTargetState {
                format,
                blend: Some(blend),
                write_mask: wgpu::ColorWrites::ALL,
            })],
            compilation_options: Default::default(),
        }),
        multiview_mask: None,
        cache: None,
    })
}
