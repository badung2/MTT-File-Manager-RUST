# Lazy DX12 adapter enumeration

Source: `wgpu-hal` 29.0.4 from crates.io, excluding examples and packaging metadata.
The local change in `src/dx12/instance.rs` lets the main window sort DXGI
handles before `Adapter::expose` creates each D3D12 device. The iterator uses
the upstream adapter exclusions, device factory and capability checks. Standard
enumeration still collects all adapters in DXGI order.


# Optional native opening motion for the existing DX12 visual

The host can find its exact already-created DirectComposition target through
an owning-thread weak HWND registry; the registry does not keep a destroyed
surface or target alive. The opt-in host calls `IDCompositionVisual3` on that
visual only. The optional 120 ms native ease-out animates a ready visual from
25 percent to full opacity. A resident window is temporarily DWM-cloaked
before its ordinary native show. The host signals distinct, persistent native
DX12 fences on the exact render and presentation queues after a normal root
Present. One background waiter waits both with a shared deadline and requests
a DWM flush. Its private generation-qualified completion releases the cloak;
the native HWND deadline fails open if the compositor stalls. No GPU polling
lock or DWM wait is held by the UI thread. The existing swapchain, alpha mode,
geometry, renderer and native close path are unchanged. OS-disabled motion
uses the same readiness gate without changing opacity; unsupported targets
simply use their normal path.
