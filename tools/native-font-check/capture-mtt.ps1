param(
    [Parameter(Mandatory=$true)][string]$Baseline,
    [Parameter(Mandatory=$true)][string]$Candidate
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing, System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class NativeAppCapture {
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd, int command);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, int data, UIntPtr extra);
}
'@
$null = [NativeAppCapture]::SetThreadDpiAwarenessContext([IntPtr](-4))
$os = Get-CimInstance Win32_OperatingSystem
if ($os.Caption -notlike '*Windows 11*') { throw 'Capture must use Windows 11.' }
Write-Host "$($os.Caption) build $($os.BuildNumber)"

$fixture = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'MTT-Typography-Test') -Force
foreach ($name in @('Nexon', 'Program Files', '인터페이스 글꼴', '한글 Nexon Program Files 폴더', '파일명 Nexon_세로획 ㅣ 테스트-2026.txt')) {
    $null = New-Item -ItemType Directory -Path (Join-Path $fixture.FullName $name) -Force
}
$nativePaths = @($Baseline,$Candidate) | ForEach-Object {
    $matches = @(Get-ChildItem -LiteralPath $_ -Recurse -Filter 'mtt-file-manager.exe' -File)
    if ($matches.Count -ne 1) { throw "Expected one MTT executable under $_." }
    $matches[0].FullName
}
# On the disposable runner only; do not alter an existing app profile.
$state = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager\state\app_state.db'
if (Test-Path $state) { throw 'Expected a blank runner profile.' }
$env:MTT_FIXTURE_STATE = $state
@'
import os, sqlite3
from pathlib import Path
p = Path(os.environ["MTT_FIXTURE_STATE"])
p.parent.mkdir(parents=True, exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute("CREATE TABLE user_preferences (key TEXT PRIMARY KEY, value TEXT)")
    db.executemany("INSERT INTO user_preferences VALUES (?,?)", [
        ("language", "ko-KR"), ("theme_mode", "light"), ("view_mode", "list"),
        ("interface_scale", "1"), ("list_stripes_enabled", "false"),
        ("dual_panel_enabled", "false"), ("minimize_to_tray", "false"),
    ])
'@ | python -
if ($LASTEXITCODE) { throw 'Failed to seed synthetic fixture preferences.' }
$out = New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE 'native-ui-captures') -Force
$ws = New-Object -ComObject WScript.Shell

function Capture-Window {
    param([IntPtr]$Handle,[string]$Name)
    if ([NativeAppCapture]::GetForegroundWindow() -ne $Handle) {
        throw 'MTT must be the foreground window before capturing.'
    }
    $rect = New-Object NativeAppCapture+Rect
    if (-not [NativeAppCapture]::GetWindowRect($Handle,[ref]$rect)) { throw 'Missing app bounds.' }
    $screen = [Windows.Forms.Screen]::FromHandle($Handle).Bounds
    $safeCapture = [Drawing.Rectangle]::Intersect($screen,
        [Drawing.Rectangle]::FromLTRB($rect.Left,$rect.Top,$rect.Right,$rect.Bottom))
    $image = [Drawing.Bitmap]::new($safeCapture.Width,$safeCapture.Height)
    $graphics = [Drawing.Graphics]::FromImage($image)
    try {
        $graphics.CopyFromScreen($safeCapture.Left,$safeCapture.Top,0,0,$safeCapture.Size)
        $image.Save((Join-Path $out.FullName ($Name + '.png')), [Drawing.Imaging.ImageFormat]::Png)
    } finally { $graphics.Dispose(); $image.Dispose() }
}

function Find-Element {
    param($Root,[string]$Name)
    $condition = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::NameProperty,$Name
    )
    $Root.FindFirst([Windows.Automation.TreeScope]::Descendants,$condition)
}

function Click-Element {
    param($Element)
    $bounds = $Element.Current.BoundingRectangle
    if ($bounds.IsEmpty -or $Element.Current.IsOffscreen) { throw 'UI element is not visible.' }
    $null = [NativeAppCapture]::SetCursorPos([int]($bounds.Left+$bounds.Width/2),[int]($bounds.Top+$bounds.Height/2))
    [NativeAppCapture]::mouse_event(0x0002,0,0,0,[UIntPtr]::Zero)
    [NativeAppCapture]::mouse_event(0x0004,0,0,0,[UIntPtr]::Zero)
}

$captureErrors = @()
for ($case=0;$case -lt 2;$case++) {
    $label = @('baseline','hybrid')[$case]
    $exe = $nativePaths[$case]
    $arguments = @('--open-folder', ('"{0}"' -f $fixture.FullName))
    $app = Start-Process -FilePath $exe -ArgumentList $arguments -WorkingDirectory (Split-Path $exe) -PassThru
    try {
        $hwnd = [IntPtr]::Zero
        for ($attempt=0;$attempt -lt 30;$attempt++) {
            $app.Refresh()
            if ($app.HasExited) { throw "$label app exited before display: $($app.ExitCode)" }
            $hwnd = $app.MainWindowHandle
            if ($hwnd -ne [IntPtr]::Zero) { break }
            Start-Sleep -Seconds 1
        }
        if ($hwnd -eq [IntPtr]::Zero -or $app.MainWindowTitle -notlike '*MTT*') {
            throw "Cannot identify $label MTT window."
        }
        $null = [NativeAppCapture]::ShowWindow($hwnd,3)
        $null = $ws.AppActivate($app.Id)
        $null = [NativeAppCapture]::SetForegroundWindow($hwnd)
        Start-Sleep -Seconds 2
        $dpi = [NativeAppCapture]::GetDpiForWindow($hwnd)
        if ($dpi -ne 96) { throw "Expected physical 96 DPI, got $dpi." }
        Capture-Window $hwnd "$label-file-list-96dpi"
        [Windows.Forms.SendKeys]::SendWait('^,')
        Start-Sleep -Milliseconds 900
        $root = [Windows.Automation.AutomationElement]::FromHandle($hwnd)
        $appearance = Find-Element $root '모양'
        if (-not $appearance) { $appearance = Find-Element $root 'Appearance' }
        if (-not $appearance) { throw 'No Appearance settings navigation found.' }
        Click-Element $appearance
        Start-Sleep -Milliseconds 900
        $font = Find-Element $root '인터페이스 글꼴'
        if (-not $font) { $font = Find-Element $root 'Interface Font' }
        if (-not $font -or $font.Current.IsOffscreen) {
            $bounds = $root.Current.BoundingRectangle
            $null = [NativeAppCapture]::SetCursorPos([int]($bounds.Left+0.70*$bounds.Width),[int]($bounds.Top+0.63*$bounds.Height))
            [NativeAppCapture]::mouse_event(0x0800,0,0,-240,[UIntPtr]::Zero)
            Start-Sleep -Milliseconds 750
        }
        Capture-Window $hwnd "$label-appearance-settings-96dpi"
    } catch {
        $captureErrors += "$label : $($_.Exception.Message)"
        Write-Warning $captureErrors[-1]
    } finally {
        $app.Refresh()
        if (-not $app.HasExited) {
            $null = $app.CloseMainWindow()
            if (-not $app.WaitForExit(6000)) { $app.Kill(); $app.WaitForExit() }
        }
    }
}

if ($captureErrors.Count) { throw ($captureErrors -join '; ') }
