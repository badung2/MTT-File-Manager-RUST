# Local lazy adapter patch

`WgpuConfiguration::native_adapter_candidates` lets the main DX12 window
provide adapters in display preference order. The selector checks surface
compatibility and limits on each candidate, then requests its device. A failed
attempt advances the iterator; success stops before probing further devices.
Other clients keep full enumeration by default.

# Local adapter lifetime patch

The File Manager enables `WgpuConfiguration::release_unused_adapters` for
DX12. With full enumeration, selection sees all adapters. After renderer creation, only the
selected adapter stays in `RenderState::available_adapters`. A short-lived
thread drops the enumeration handles to keep driver teardown off the UI thread.
The option defaults to false for other clients, including viewers.

# Local opaque-root-swapchain patch

Upstream: egui-wgpu 0.35.0 (crates.io), source otherwise unchanged.

eframe decides once, from the root viewport's `transparent` flag, whether every
wgpu surface gets an alpha-capable `CompositeAlphaMode`. MTT needs independent
alpha for floating tab previews, Properties and optional window effects.

An alpha-composited root swapchain made DWM blend the whole main window every
frame. On an integrated GPU that halved the presentation rate while scrolling
(frames alternated between 16 and 33 ms; CPU work stayed at 2-4 ms per frame).
With an opaque root swapchain the same scenario ran at a steady 60 fps.

`Painter::install_surface` keeps the root opaque unless the app requests
premultiplied alpha through `RenderState::root_alpha`. A change to this flag
replaces the root surface before frame skipping: DXGI `ResizeBuffers` cannot
change the alpha mode. The device, renderer, textures, window and child surfaces
stay alive. Active effects at positive intensity share the same surface. Zero
intensity restores the opaque surface. Set `MTT_WGPU_ROOT_ALPHA=1` to force the
upstream behavior for comparison.

Surface recreation or acquisition can fail after egui has consumed texture
updates. `TextureUpdates` submits pending writes and frees retired textures
on those paths too. A lost surface retries at most once every 250 ms after
a failed attempt, using the latest size. If alpha support changes, the host
gets a repaint to synchronize native materials before the next present.

In-window menus and tooltips use egui's standard premultiplied alpha blending
over the existing frame, including opaque thumbnail pixels. Only the completed
window surface is composited over the Windows backdrop.

# Local identical-frame skip patch

Background bookkeeping (drive polling, memory maintenance, worker results)
wakes eframe for a UI pass even when nothing on screen changes. Upstream renders
and presents every such frame, which shows up as periodic GPU activity while the
app sits idle in the background, on both adapters when the render and display
GPUs differ.

`Painter::paint_and_update_textures` now hashes everything that determines a
surface's pixels (`src/frame_skip.rs`: size, pixels-per-point, clear color, clip
rects, texture ids, vertices and indices). When the hash matches the frame last
presented on that surface, no texture changed, no screenshot is requested, no
paint callback is present and the surface needs no reconfiguration, the frame
is skipped before any buffer upload, swapchain acquire or present. The
compositor keeps showing the last presented image. Any surface (re)configure or
acquire failure clears the stored hash, so the next frame always paints.
Texture changes invalidate every viewport before presentation, including
updates received by a closing window with no drawable. This covers partial
updates to shared textures whose ids and geometry remain unchanged.

DWM does not keep the presented image across every window-manager transition:
after minimize/restore an unpainted window shows nothing. The skip is therefore
opt-in (`winit::set_identical_frame_skip`) and each stored hash carries a global
present epoch. A host that enables the skip must call
`winit::invalidate_presented_frames` whenever the OS may need new pixels. MTT
enables it from the main window subclass, which invalidates on `WM_SIZE`,
`WM_SHOWWINDOW`, `WM_DISPLAYCHANGE`, `WM_DPICHANGED` and `WM_PAINT` with a real
update region. Viewer processes do not opt in and keep upstream behavior.

Set `MTT_WGPU_PRESENT_UNCHANGED=1` to restore the upstream behavior for
comparison.

# Local root present size record

The host cloaks its main window during startup and reveals it once a frame
exists at the final window size. Counting egui passes is not enough: a pass can
run before the swapchain is reconfigured to the new size, and with a copy-based
present (Vulkan on Intel, "Composed: Copy with GPU GDI") the screen keeps
showing the previous, smaller frame after the reveal.

`Painter::paint_and_update_textures` records the surface size of every frame
presented on the root viewport (`src/present_record.rs`), and
`winit::last_root_present_size` exposes it to the host.

# Windows interactive resize

The manager scopes `winit::live_resize::prepare` to the root window's early
resize callback. DX12 renders to its DirectComposition swapchain and holds
the completed frame until the native client rectangle matches. The visual
is clipped by the window, so the backing buffers can grow in steps. During
the drag the swapchain allows three frames in flight to avoid stalling on a
buffer still held by the compositor. The viewport and the root present record
use the client size. The first regular paint restores an exact-size swapchain
and the configured frame latency. The experimental HWND swapchain
stays on its ordinary path because it scales buffers to fit the window.

When Windows exposes the compositor clock, the manager waits for the next
interval with the frame ready, before committing the window geometry.

On Windows a Vulkan swapchain may require the current HWND extent. Using
the proposed extent too early can stretch the frame to the old width, and
recreating the swapchain after each native change can leave a blank strip.
For the manager's BGRA or RGBA surface, the early pass renders into a texture
and supplies padded rows for an opaque child window below the video. The
texture, readback buffer and bitmap are reused while the requested size fits.
Anchoring the image to the bottom-right corner lets Windows move it with the
client edges, even when the allocation stays the same.

On release the manager copies the last image to the owner's redirection
bitmap, queues a normal paint to configure the final size, then uncovers the
client for one more paint. A copy-based present can skip pixels covered by
the child. Secondary viewports and standalone viewers keep their normal
presentation paths.

# Windows native font atlas coverage

Windows font atlas texels may store independent RGB coverage while retaining
exact grayscale coverage in alpha. The reserved Managed(0) texture uses a
gray-coverage-only pipeline for transparent or unknown destinations,
unsupported devices, and the unchanged generic render() entry point.

Only an explicitly opaque root presentation with a gamma BGRA8/RGBA8
surface, no MSAA, and a device with optional DUAL_SOURCE_BLENDING enables
RGB coverage. The dual-source shader uses the premultiplied vertex color
and the per-channel mask separately; the original alpha equation,
dithering, filtering and regular image blend are unchanged. All pipelines
share the same vertex layout and bindings. The root's nontransparent Auto
request is made explicit Opaque where supported. Transparent and child
surface requests are unchanged. Live-resize bitmap output remains gray.

The shared shader source is moved to src/egui_common.wgsl and concatenated
with the ordinary, grayscale-atlas, or RGB-atlas fragment source. The
dual-source module has a single fragment entry point and is never compiled
without the feature. The application must check
Renderer::supports_rgb_font_atlas() for its actual device before generating
RGB atlas texels; other backends such as Glow must keep the old grayscale
rasterizer output. This avoids stale RGB masks on a renderer that cannot
blend them.


# Fresh root presentation notification

The root present-size record also increments a serial at an actual root
`present` and optionally invokes a host callback on the UI/present thread.
Only a normal root present calls the optional host callback with the serial,
pixel size and borrowed device/queue from that exact submission. The host
signals native queue-completion fences, releases the borrowed handles and
waits on a background worker; it must not block, render or reconfigure in the
callback. Deferred live resize still records its serial and size using its
own completion contract. Existing identical-frame skipping, child viewports
and default presentation remain unchanged. Native compositor motion runs
independently of the application's render loop.

### Warm resident repaint receipt

The optional, one-shot root reuse hook runs only during the actual first root
paint pass when its full pixel signature and texture generation match the
previous normal root Present on the current, unreconfigured DX12 surface.
The HAL must confirm its exact latest successful flip-model Present reached
the display. A matching signature alone is not enough. This does not replace
native present invalidation or skip the forced fresh paint on the normal
resident-open path. Unknown receipts, live resize, changed textures or surface
state preserve the existing fresh-Present readiness gate.

# Local ordinary resident hide paint hold

eframe 0.35.0 reads the root's visibility before app logic. If that logic
handles ordinary resident X-close, its final UI is empty but the cached visible
flag can still cause a Present, replacing the last complete frame. The host
sets a thread-local hold only for the ordinary eligible native root hide and
clears it on the actual Show or destruction. The painter checks the current
native visibility as well; a cold cloak, unknown/visible root, or child
viewport must not skip. Shared texture deltas still upload, texture epochs
and surface configuration changes still invalidate reuse, and the native
restore retains its normal forced Present/readiness fallback.
