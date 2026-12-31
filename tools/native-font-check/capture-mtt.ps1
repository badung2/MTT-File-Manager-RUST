param(
    [string]$Baseline,
    [Parameter(Mandatory=$true)][string]$Candidate,
    [switch]$CandidateOnly
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing, System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
public static class NativeAppCapture {
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr dc, uint flags);
    [DllImport("user32.dll")] private static extern bool ScreenToClient(IntPtr hwnd, ref Point point);
    [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("dwmapi.dll")] public static extern int DwmFlush();
    public static bool PostAppMove(IntPtr hwnd, int clientX, int clientY) {
        return PostMessage(hwnd,0x0200,IntPtr.Zero,new IntPtr((clientY << 16) | (clientX & 0xffff)));
    }

    public static bool PostAppClick(IntPtr hwnd, int x, int y) {
        var pt = new Point { X=x, Y=y };
        if (!ScreenToClient(hwnd,ref pt) || pt.X < 0 || pt.Y < 0) return false;
        var lp = new IntPtr((pt.Y << 16) | (pt.X & 0xffff));
        return PostMessage(hwnd, 0x0200, IntPtr.Zero, lp) &&
            PostMessage(hwnd, 0x0201, new IntPtr(1), lp) &&
            PostMessage(hwnd, 0x0202, IntPtr.Zero, lp);
    }
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hwnd, int command);
    [StructLayout(LayoutKind.Sequential)]
    public struct Point { public int X, Y; }
    private delegate bool EnumWindowCallback(IntPtr hwnd, IntPtr data);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowCallback callback, IntPtr data);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr hwnd, int attribute, out uint value, int size);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int size);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(Point pos);
    [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int w, int h, uint flags);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    public static string Title(IntPtr hwnd) {
        var title = new StringBuilder(512);
        GetWindowText(hwnd,title,title.Capacity);
        return title.ToString();
    }
    public static bool Cloaked(IntPtr hwnd) {
        uint state;
        return DwmGetWindowAttribute(hwnd, 14, out state, 4) == 0 && state != 0;
    }
    public static IntPtr FindVisibleMainWindow(uint target) {
        var result = IntPtr.Zero;
        EnumWindows((hwnd, _) => {
            uint pid;
            GetWindowThreadProcessId(hwnd, out pid);
            if (pid != target || !IsWindowVisible(hwnd) || Cloaked(hwnd) || !(Title(hwnd).Contains("BD Explorer") || Title(hwnd).Contains("MTT File Manager")))
                return true;
            result = hwnd;
            return false;
        }, IntPtr.Zero);
        return result;
    }
    public static bool ForegroundByClick(IntPtr hwnd, int x, int y) {
        // Only this disposable runner. Put the verified test app above the
        // runner console, then let an ordinary click give it keyboard focus.
        SetWindowPos(hwnd, new IntPtr(-1), 0, 0, 0, 0, 0x0013);
        Thread.Sleep(700);
        var hit = GetAncestor(WindowFromPoint(new Point { X=x, Y=y }), 2);
        if (hit != hwnd) {
            Console.WriteLine("Focus point {0},{1}: foreground=\"{2}\", hit=\"{3}\", target cloaked={4}", x, y, Title(GetForegroundWindow()), Title(hit), Cloaked(hwnd));
            return false;
        }
        SetCursorPos(x,y);
        mouse_event(0x0002,0,0,0,UIntPtr.Zero);
        mouse_event(0x0004,0,0,0,UIntPtr.Zero);
        return true;
    }
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, int data, UIntPtr extra);
}
'@
$null = [NativeAppCapture]::SetThreadDpiAwarenessContext([IntPtr](-4))
$os = Get-CimInstance Win32_OperatingSystem
if ($os.Caption -notlike '*Windows 11*') { throw 'Capture must use Windows 11.' }
Write-Host "$($os.Caption) build $($os.BuildNumber)"

$fixture = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'MTT-Typography-Test') -Force
foreach ($name in @('Nexon', 'Program Files', '인터페이스 글꼴', '한글 Nexon Program Files 폴더', '파일명 Nexon_세로획 ㅣ 테스트-2026.txt', '로컬 디스크_컬 웨_하드웨어.txt')) {
    $path = Join-Path $fixture.FullName $name
    if ($name.EndsWith('.txt')) {
        $null = New-Item -ItemType File -Path $path -Force
    } else {
        $null = New-Item -ItemType Directory -Path $path -Force
    }
}
if ($CandidateOnly) { $Baseline = $Candidate }
if (-not $Baseline) { throw 'Baseline is required unless CandidateOnly is selected.' }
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
        ("window_is_maximized", "false"), ("window_width", "1100"), ("window_height", "700"),
        ("show_preview_panel", "true"), ("autohide_preview_panel", "false"), ("diagnostic_mode", "true"),
    ])
'@ | python -
if ($LASTEXITCODE) { throw 'Failed to seed synthetic fixture preferences.' }
$seed = [IO.File]::ReadAllBytes($state)
$out = New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE 'native-ui-captures') -Force
$ws = New-Object -ComObject WScript.Shell

function Capture-Window {
    param([IntPtr]$Handle,[string]$Name)
    # Accessibility state can be committed before the WGPU swapchain presents
    # the corresponding frame. Nudge this verified app HWND, wait for repaint
    # and DWM composition, and only then take the actual pixels.
    $null = [NativeAppCapture]::PostAppMove($Handle,8,40)
    Start-Sleep -Milliseconds 800
    $null = [NativeAppCapture]::PostAppMove($Handle,9,41)
    Start-Sleep -Milliseconds 1400
    $null = [NativeAppCapture]::DwmFlush()
    $rect = New-Object NativeAppCapture+Rect
    if (-not [NativeAppCapture]::GetWindowRect($Handle,[ref]$rect)) { throw 'Missing app bounds.' }
    $width = $rect.Right - $rect.Left
    $height = $rect.Bottom - $rect.Top
    $image = [Drawing.Bitmap]::new($width,$height)
    $graphics = [Drawing.Graphics]::FromImage($image)
    try {
        $fromWindow = $false
        if ([NativeAppCapture]::GetForegroundWindow() -eq $Handle) {
            # Copy only the visible client pixels of the verified synthetic app.
            $screen = [Windows.Forms.Screen]::FromHandle($Handle).Bounds
            $visible = [Drawing.Rectangle]::Intersect($screen,
                [Drawing.Rectangle]::FromLTRB($rect.Left,$rect.Top,$rect.Right,$rect.Bottom))
            $graphics.CopyFromScreen($visible.Left,$visible.Top,$visible.Left-$rect.Left,$visible.Top-$rect.Top,$visible.Size)
        } else {
            # Occlusion by the hosted image must never leak another window.
            $dc = $graphics.GetHdc()
            try { $fromWindow = [NativeAppCapture]::PrintWindow($Handle,$dc,2) }
            finally { $graphics.ReleaseHdc($dc) }
            if (-not $fromWindow) { throw "PrintWindow failed for $Name." }
        }
        $colors = New-Object 'System.Collections.Generic.HashSet[int]'
        for ($x=25;$x -lt $width-20;$x+=13) {
            for ($y=25;$y -lt $height-20;$y+=13) {
                $null = $colors.Add($image.GetPixel($x,$y).ToArgb())
            }
        }
        if ($colors.Count -lt 10) { throw "No rendered app content in $Name." }
        $image.Save((Join-Path $out.FullName ($Name + '.png')), [Drawing.Imaging.ImageFormat]::Png)
        Write-Host "Captured $Name at ${width}x${height}, offscreen=$fromWindow, sampled colors=$($colors.Count)."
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
    param($Element,[IntPtr]$Handle)
    $invoke = $null
    if ($Element.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern,[ref]$invoke)) {
        $invoke.Invoke()
        return
    }
    $bounds = $Element.Current.BoundingRectangle
    if ($bounds.IsEmpty -or $Element.Current.IsOffscreen) { throw 'UI element is not visible.' }
    $px = [int]($bounds.Left+$bounds.Width/2)
    $py = [int]($bounds.Top+$bounds.Height/2)
    if ([NativeAppCapture]::GetForegroundWindow() -ne $Handle) {
        if (-not [NativeAppCapture]::PostAppClick($Handle,$px,$py)) { throw 'Could not click verified app control.' }
    } else {
        $null = [NativeAppCapture]::SetCursorPos($px,$py)
        [NativeAppCapture]::mouse_event(0x0002,0,0,0,[UIntPtr]::Zero)
        [NativeAppCapture]::mouse_event(0x0004,0,0,0,[UIntPtr]::Zero)
    }
}

$captureErrors = @()
$log = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager\logs\diagnostic.log'
foreach ($case in $(if ($CandidateOnly) { @(1,2) } else { @(0,1,2,3,4) })) {
    $label = @('baseline','central-light','central-dark','central-light-computer','central-dark-computer')[$case]
    $computerCase = $case -ge 3
    $exe = $nativePaths[[Math]::Min($case,1)]
    if ($case -gt 0) {
        # Reset only the application profile that this disposable fixture created.
        foreach ($f in @("${state}-wal", "${state}-shm")) {
            if (Test-Path -LiteralPath $f -PathType Leaf) { Remove-Item -LiteralPath $f -Force }
        }
        [IO.File]::WriteAllBytes($state,$seed)
        # Delete only diagnostics created by this synthetic-runner fixture.
        if (Test-Path -LiteralPath $log -PathType Leaf) { Remove-Item -LiteralPath $log -Force }
    }
    $env:MTT_FIXTURE_DARK = if ($case -in @(2,4)) { '1' } else { '0' }
    $env:MTT_FIXTURE_COMPUTER = if ($computerCase) { '1' } else { '0' }
    @'
import os,sqlite3
with sqlite3.connect(os.environ["MTT_FIXTURE_STATE"]) as db:
    if os.environ["MTT_FIXTURE_DARK"] == "1":
        db.execute("UPDATE user_preferences SET value='dark' WHERE key='theme_mode'")
    if os.environ["MTT_FIXTURE_COMPUTER"] == "1":
        db.execute("INSERT OR REPLACE INTO user_preferences VALUES ('startup_location','computer')")
'@ | python -
    if ($LASTEXITCODE) { throw 'Failed to seed the native rendering test variant.' }
    $startArgs=@{FilePath=$exe;WorkingDirectory=(Split-Path $exe);PassThru=$true}
    if (-not $computerCase) { $startArgs.ArgumentList=@('--open-folder', ('"{0}"' -f $fixture.FullName)) }
    $app = Start-Process @startArgs
    try {
        $hwnd = [IntPtr]::Zero
        for ($attempt=0;$attempt -lt 45;$attempt++) {
            $app.Refresh()
            if ($app.HasExited) { throw "$label app exited before display: $($app.ExitCode)" }
            $hwnd = [NativeAppCapture]::FindVisibleMainWindow([uint32]$app.Id)
            if ($hwnd -ne [IntPtr]::Zero) { break }
            Start-Sleep -Seconds 1
        }
        if ($hwnd -eq [IntPtr]::Zero) {
            throw "Cannot identify a visible $label MTT File Manager window (PID $($app.Id))."
        }
        $null = [NativeAppCapture]::ShowWindowAsync($hwnd,3)
        for ($activate = 0; $activate -lt 4; $activate++) {
            $foreground = [NativeAppCapture]::GetForegroundWindow()
            if ($foreground -eq $hwnd) { break }
            # The hosted Windows ARM image can show its unrelated account prompt.
            # Do not read or interact with its contents; minimize only that window.
            if ([NativeAppCapture]::Title($foreground) -eq 'Microsoft account') {
                Write-Host 'Minimizing the unrelated hosted-runner window.'
                $null = [NativeAppCapture]::ShowWindowAsync($foreground,6)
            }
            $null = $ws.AppActivate($app.Id)
            $null = [NativeAppCapture]::SetForegroundWindow($hwnd)
            Start-Sleep -Milliseconds 600
        }
        if ([NativeAppCapture]::GetForegroundWindow() -ne $hwnd) {
            $target = New-Object NativeAppCapture+Rect
            if (-not [NativeAppCapture]::GetWindowRect($hwnd,[ref]$target)) { throw 'Missing app bounds.' }
            $screen = [Windows.Forms.Screen]::FromHandle($hwnd).WorkingArea
            $visible = [Drawing.Rectangle]::Intersect($screen,
                [Drawing.Rectangle]::FromLTRB($target.Left,$target.Top,$target.Right,$target.Bottom))
            Write-Host "App bounds $($target.Left),$($target.Top),$($target.Right),$($target.Bottom); visible: $visible"
            $clicked = [NativeAppCapture]::ForegroundByClick($hwnd,
                [int]($visible.Left + 0.65 * $visible.Width),
                [int]($visible.Top + 0.80 * $visible.Height))
            if (-not $clicked) { Write-Host 'MTT is occluded. Using an isolated window capture.' }
        }
        Start-Sleep -Seconds 2
        $dpi = [NativeAppCapture]::GetDpiForWindow($hwnd)
        if ($dpi -ne 96) { throw "Expected physical 96 DPI, got $dpi." }
        $root = [Windows.Automation.AutomationElement]::FromHandle($hwnd)
        if ($computerCase) {
            # Startup preferences deterministically open This PC. The custom
            # painted sidebar has no accessible click label, so do not guess
            # coordinates for navigation.
            $hardware = $null
            for ($i=0;$i -lt 8;$i++) {
                $root = [Windows.Automation.AutomationElement]::FromHandle($hwnd)
                $hardware = Find-Element $root '프로세서:'
                if (-not $hardware) { $hardware = Find-Element $root 'Processor:' }
                if (-not $hardware) { $hardware = Find-Element $root '하드웨어' }
                if (-not $hardware) { $hardware = Find-Element $root 'Hardware' }
                if ($hardware -and -not $hardware.Current.IsOffscreen) { break }
                Start-Sleep -Milliseconds 750
            }
            Capture-Window $hwnd "$label-this-pc-96dpi"
            if (-not $hardware -or $hardware.Current.IsOffscreen) {
                Write-Warning 'Hardware inspector was not confirmed through accessibility; inspect the image before accepting.'
            } else { Write-Host 'This PC hardware inspector confirmed.' }
        } else {
            Capture-Window $hwnd "$label-file-list-96dpi"
            if ([NativeAppCapture]::GetForegroundWindow() -eq $hwnd) {
                [Windows.Forms.SendKeys]::SendWait('^,')
            } else {
                # The bottom toolbar's first control is Settings. Send the click
                # only to this verified MTT window, never to the occluding prompt.
                $target = New-Object NativeAppCapture+Rect
                $null = [NativeAppCapture]::GetWindowRect($hwnd,[ref]$target)
                if (-not [NativeAppCapture]::PostAppClick($hwnd,($target.Left+25),($target.Bottom-23))) {
                    throw 'Could not request Settings in the verified app.'
                }
            }
            Start-Sleep -Milliseconds 900
            $appearance = Find-Element $root '모양'
            if (-not $appearance) { $appearance = Find-Element $root 'Appearance' }
            if (-not $appearance) { throw 'No Appearance navigation option in the captured Settings window.' }
            # Confirmed settings are visible before trying to navigate.
            Capture-Window $hwnd "$label-general-settings-96dpi"
            Click-Element $appearance $hwnd
            Start-Sleep -Milliseconds 1000
            $root = [Windows.Automation.AutomationElement]::FromHandle($hwnd)
            $font = Find-Element $root '인터페이스 글꼴'
            if (-not $font) { $font = Find-Element $root 'Interface Font' }
            if ($font -and -not $font.Current.IsOffscreen) {
                Capture-Window $hwnd "$label-appearance-font-96dpi"
            } else {
                Write-Host 'Appearance font row was not visibly confirmed; keep the General settings capture.'
            }
            Write-Host "Captured the $label file list and settings at $dpi DPI."
        }
        if ($case -gt 0) {
            if (-not (Test-Path -LiteralPath $log -PathType Leaf)) { throw 'Native app diagnostic log missing.' }
            $nativeLines = @(Get-Content -LiteralPath $log | Select-String -SimpleMatch '[NATIVE-TEXT]')
            if (-not ($nativeLines -match 'configured glyph renderer') -or -not ($nativeLines -match 'gray cache-miss glyphs=')) {
                throw 'Native renderer was not confirmed in the running application.'
            }
            $nativeLines | Out-File -LiteralPath (Join-Path $out.FullName "$label-native-text-counters.txt") -Encoding utf8
        }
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

# The actual rendered list must differ in brightness, not just the preference DB.
if ($CandidateOnly) {
    $luminance = @{}
    foreach ($mode in @('light','dark')) {
        $img = [Drawing.Bitmap]::new((Join-Path $out.FullName "central-$mode-file-list-96dpi.png"))
        try {
            $samples = [Collections.Generic.List[double]]::new()
            for ($x=[int]($img.Width/3);$x -lt $img.Width-15;$x+=13) {
                for ($y=[int]($img.Height/4);$y -lt $img.Height-45;$y+=13) {
                    $pixel = $img.GetPixel($x,$y)
                    $samples.Add(0.2126*$pixel.R + 0.7152*$pixel.G + 0.0722*$pixel.B)
                }
            }
            $luminance[$mode] = ($samples | Measure-Object -Average).Average
        } finally { $img.Dispose() }
    }
    if (($luminance.light - $luminance.dark) -lt 60) {
        throw 'Light and dark rendered desktop surfaces did not exhibit expected contrast.'
    }
    Write-Host "PASS: actual rendered light/dark list luminance $([math]::Round($luminance.light,1))/$([math]::Round($luminance.dark,1)); native text renderer confirmed in both themes."
}
