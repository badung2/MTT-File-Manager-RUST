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
visual only. A bounded native holding animation starts at 25 percent opacity
and ends opaque at 550 ms even if the host stops servicing events. A fresh
root present can replace the hold with a 120 ms ease-out native opacity
animation ending at 1.0. The existing swapchain, its alpha mode, window
geometry and renderer are not changed. A failed or cancelled request restores
full opacity best effort; unsupported targets simply use their normal path.
