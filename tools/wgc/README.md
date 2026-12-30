# HWND-only Windows Graphics Capture fallback

Compile on an existing Windows SDK / MSVC runner; no package installs:

```powershell
./build-windows.ps1 -OutputDirectory wgc-tools
```

If this shell already has VS developer environment, compile directly:

```powershell
cl.exe /nologo /std:c++17 /EHsc /O2 /DUNICODE /D_UNICODE capture-window.cpp /link windowsapp.lib d3d11.lib dxgi.lib dwmapi.lib user32.lib
```

Invoke for the real MTT app's already verified HWND and PID, including the
actual executable path:

```powershell
$hwnd = [long]$app.MainWindowHandle
& ./wgc-tools/mtt-window-capture.exe $hwnd $app.Id $app.Path mtt-before.bmp
if ($LASTEXITCODE) { throw 'HWND capture failed' }
```

- Targets only the top-level visible HWND from the supplied PID and confirmed
  executable path ending in `mtt-file-manager.exe`. Never captures a monitor.
- Uses Windows.Graphics.Capture `CreateForWindow` instead of GDI/foreground
  screenshots. No picker, keyboard, mouse, sign-in, or capture permission
  UI requested.
- Occlusion by a separate normal window should not affect compositor capture.
  Minimized or cloaked windows are rejected. OS policy/graphics limitations
  may prevent capture; in that case the helper fails instead of writing
  unrelated or blank desktop screenshots.
- Writes matching physical ContentSize as top-down unresampled BGRA8 BMP;
  alpha normalized to 255. No RGB text-color transformation. Captures of
  resized or uniformly colored frames are rejected. Existing output files
  are not overwritten.
- Output diagnostics include pixel size and DWM extended window bounds.
  A caller should examine the bitmap visually and check expected application
  text; nonblank content alone is not a visual acceptance test.
- Requires C++/WinRT projection headers and the standard Windows SDK libraries.
  Hardware D3D11 first, fallback WARP. Local cloud environment is Linux;
  Windows compiler/API runtime behavior must be verified on the Windows runner.
