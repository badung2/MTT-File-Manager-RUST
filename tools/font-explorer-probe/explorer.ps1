$ErrorActionPreference = 'Stop'
if ($env:PROCESSOR_ARCHITECTURE -ne 'ARM64') {
    Write-Host "PowerShell architecture: $env:PROCESSOR_ARCHITECTURE"
}
$os = Get-CimInstance Win32_OperatingSystem
Write-Host "OS: $($os.Caption), build $($os.BuildNumber), session $((Get-Process -Id $PID).SessionId)"
if ($os.Caption -notlike '*Windows 11*') { throw 'Not Windows 11' }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public class NativeExplorer {
  [StructLayout(LayoutKind.Sequential)]
  public struct RECT { public int left, top, right, bottom; }
  [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
  [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd, int command);
}
'@
$null = [NativeExplorer]::SetThreadDpiAwarenessContext([IntPtr](-4))
$wanted = @('Nexon', 'Program Files', '인터페이스 글꼴', '이 글꼴의 글자 크기', '파일명 한글')
$fixture = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'MTT-Typography-Fixture') -Force
foreach ($name in $wanted) {
    $null = New-Item -ItemType Directory -Path (Join-Path $fixture.FullName $name) -Force
}
$shell = New-Object -ComObject Shell.Application
$shell.Explore($fixture.FullName)
$window = $null
for ($tries=0; $tries -lt 30; $tries++) {
    $window = @($shell.Windows() | Where-Object {
        try { $_.Document.Folder.Self.Path -eq $fixture.FullName } catch { $false }
    }) | Select-Object -First 1
    if ($window) { break }
    Start-Sleep -Seconds 1
}
if (-not $window) { throw 'Explorer fixture window not exposed in this runner session' }
$hwnd = [IntPtr]$window.HWND
$null = [NativeExplorer]::ShowWindow($hwnd, 9)
$null = [NativeExplorer]::SetForegroundWindow($hwnd)
try { $window.Document.CurrentViewMode = 4 } catch { Write-Host 'Could not set Details view' }
Start-Sleep -Milliseconds 1000
$dpi = [NativeExplorer]::GetDpiForWindow($hwnd)
Write-Host "Explorer DPI: $dpi"
$root = [Windows.Automation.AutomationElement]::FromHandle($hwnd)
$rect = New-Object NativeExplorer+RECT
if (-not [NativeExplorer]::GetWindowRect($hwnd, [ref]$rect)) { throw 'Explorer window rect unavailable' }
$boxes = @()
foreach ($name in $wanted) {
    $test = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $name)
    $match = $root.FindFirst([Windows.Automation.TreeScope]::Descendants, $test)
    if (-not $match) { throw "Expected file-list label not found: $name" }
    $bounds = $match.Current.BoundingRectangle
    if ($bounds.IsEmpty -or $match.Current.IsOffscreen) { throw "Expected visible fixture label: $name" }
    $boxes += $bounds
}
$width = $rect.right - $rect.left
$height = $rect.bottom - $rect.top
if ($width -lt 300 -or $height -lt 200 -or $width -gt 4000 -or $height -gt 4000) { throw "Unexpected Explorer window size $width x $height" }
$image = [Drawing.Bitmap]::new($width, $height)
$gfx = [Drawing.Graphics]::FromImage($image)
try {
    $hDC = $gfx.GetHdc()
    try { $printOk = [NativeExplorer]::PrintWindow($hwnd, $hDC, 2) } finally { $gfx.ReleaseHdc($hDC) }
    if (-not $printOk) {
        if ([NativeExplorer]::GetForegroundWindow() -ne $hwnd) { throw 'PrintWindow failed; Explorer not foreground' }
        $gfx.CopyFromScreen($rect.left, $rect.top, 0, 0, [Drawing.Size]::new($width,$height))
    }
    # Limit capture to the identified synthetic file-name rows, not the desktop.
    $x = [int][Math]::Max(0, ($boxes | ForEach-Object Left | Measure-Object -Minimum).Minimum - $rect.left)
    $y = [int][Math]::Max(0, ($boxes | ForEach-Object Top | Measure-Object -Minimum).Minimum - $rect.top)
    $right = [int][Math]::Min($width, $x + 310 * $dpi / 96)
    $bottom = [int][Math]::Min($height, ($boxes | ForEach-Object Bottom | Measure-Object -Maximum).Maximum - $rect.top)
    if ($right -le $x -or $bottom -le $y) { throw 'Fixture crop is empty' }
    $crop = $image.Clone([Drawing.Rectangle]::FromLTRB($x,$y,$right,$bottom), [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    try {
        $edge = 0
        $dark = 0
        for ($py=0; $py -lt $crop.Height; $py++) {
            for ($px=0; $px -lt $crop.Width; $px++) {
                $pxColor = $crop.GetPixel($px,$py)
                if ($pxColor.R -ne $pxColor.G -or $pxColor.G -ne $pxColor.B) { $edge++ }
                if ($pxColor.R -lt 180 -or $pxColor.G -lt 180 -or $pxColor.B -lt 180) { $dark++ }
            }
        }
        if ($dark -lt 20 -or $dark -gt ($crop.Width*$crop.Height*.8)) { throw "No legible field pixels in capture (dark=$dark)" }
        Write-Host "Explorer fixture crop: $($crop.Width)x$($crop.Height), RGB variant pixels $edge, dark pixels $dark"
        $out = New-Item -ItemType Directory -Path out-explorer -Force
        $crop.Save((Join-Path $out.FullName "explorer-fixture-${dpi}dpi.png"), [Drawing.Imaging.ImageFormat]::Png)
    } finally { $crop.Dispose() }
} finally {
    $gfx.Dispose()
    $image.Dispose()
}
