param([Parameter(Mandatory=$true)][string]$Candidate)
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'This proof is only for a disposable GitHub Actions runner.' }
Add-Type -AssemblyName System.Drawing,System.Windows.Forms,UIAutomationClient,UIAutomationTypes
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class ArgusDesktopProbe {
    [StructLayout(LayoutKind.Sequential)] public struct R { public int L,T,Rt,B; }
    [StructLayout(LayoutKind.Sequential)] public struct P { public int X,Y; }
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd,out R rect);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr hwnd,uint flags);
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hwnd,int show);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hwnd,IntPtr after,int x,int y,int w,int h,uint flags);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(P p);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags,uint dx,uint dy,int data,UIntPtr extra);
    public static IntPtr At(int x,int y) { return WindowFromPoint(new P { X=x,Y=y }); }
    public static void Click(int x,int y) {
        SetCursorPos(x,y); mouse_event(2,0,0,0,UIntPtr.Zero); mouse_event(4,0,0,0,UIntPtr.Zero);
    }
    public static uint Pid(IntPtr hwnd) { uint id; GetWindowThreadProcessId(hwnd,out id); return id; }
}
'@
$null=[ArgusDesktopProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
$fixture=New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'mtt-argus-actual-fixture') -Force
$shots=New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'mtt-argus-actual-shots') -Force
Set-Content -LiteralPath (Join-Path $fixture 'synthetic.txt') -Value 'MTT Argus candidate test'
$argus=Join-Path $fixture 'Argus_0.10.1_x64.exe'
Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/Ray-lea/Argus/releases/download/v0.10.1/Argus_0.10.1_x64.exe' -OutFile $argus
if ((Get-FileHash $argus -Algorithm SHA256).Hash -ne '812d1f60254ccd0c14a24a18b55605aa0f109dde2b6a08b99feb15e0d8238a54') {
    throw 'Unexpected Argus digest'
}
$env:MTT_ARGUS_TEST_STATE=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager\state\app_state.db'
if (Test-Path $env:MTT_ARGUS_TEST_STATE) { throw 'Expected disposable unseeded MTT profile' }
@'
import os, sqlite3
from pathlib import Path
p=Path(os.environ["MTT_ARGUS_TEST_STATE"])
p.parent.mkdir(parents=True, exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute("CREATE TABLE user_preferences (key TEXT PRIMARY KEY, value TEXT)")
    db.executemany("INSERT INTO user_preferences VALUES (?,?)",[
        ("language","en"),("theme_mode","dark"),("interface_scale","1"),("dual_panel_enabled","false"),
        ("minimize_to_tray","false"),("window_is_maximized","false"),("window_width","900"),("window_height","660")])
'@ | python -
if ($LASTEXITCODE) { throw 'Fixture preferences failed' }

function Wait-Until([scriptblock]$Condition,[string]$Stage,[int]$Seconds=15) {
    $sw=[Diagnostics.Stopwatch]::StartNew()
    do {
        $value=& $Condition
        if ($value) { return $value }
        Start-Sleep -Milliseconds 150
    } while ($sw.Elapsed.TotalSeconds -lt $Seconds)
    throw "Timed out: $Stage"
}
function Rect([IntPtr]$Window) {
    $r=New-Object ArgusDesktopProbe+R
    if (-not [ArgusDesktopProbe]::GetWindowRect($Window,[ref]$r)) { throw 'No target window rectangle' }
    return $r
}
function Capture([string]$Name) {
    $r=Rect $hwnd
    $screen=[Windows.Forms.Screen]::PrimaryScreen.Bounds
    $left=[Math]::Max(0,$r.L); $top=[Math]::Max(0,$r.T)
    $w=[Math]::Min($screen.Width,$r.Rt)-$left; $h=[Math]::Min($screen.Height,$r.B)-$top
    $b=[Drawing.Bitmap]::new([int]$w,[int]$h)
    try {
        $g=[Drawing.Graphics]::FromImage($b)
        try { $g.CopyFromScreen($left,$top,0,0,$b.Size) } finally { $g.Dispose() }
        $b.Save((Join-Path $shots "$Name.png"),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $b.Dispose() }
}
function Find-Name([string]$Name) {
    try {
        $a=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
        $criterion=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$Name)
        $a.FindFirst([Windows.Automation.TreeScope]::Descendants,$criterion)
    } catch { }
}
function Click-Name([string]$Name) {
    $control=Wait-Until { Find-Name $Name } "UI element $Name" 6
    $r=$control.Current.BoundingRectangle
    if ($r.Width -lt 2 -or $r.Height -lt 2) { throw "No click bounds for $Name" }
    [ArgusDesktopProbe]::Click([int]($r.Left+$r.Width/2),[int]($r.Top+$r.Height/2))
}
function Probe-Child {
    $r=Rect $hwnd
    $p=[ArgusDesktopProbe]::At([int](($r.L+$r.Rt)/2),[int](($r.T+$r.B)/2))
    $id=[ArgusDesktopProbe]::Pid($p)
    if ($id -eq $app.Id -or [ArgusDesktopProbe]::GetAncestor($p,2) -ne $hwnd) { return }
    $process=Get-Process -Id $id -ErrorAction SilentlyContinue
    if ($process.ProcessName -eq 'argus') { $p }
}
function Open-Argus {
    Click-Name 'New tab'
    Start-Sleep -Milliseconds 250
    Capture '01-plus-menu'
    Click-Name 'Task Manager'
}
$app=Start-Process -FilePath $Candidate -ArgumentList @('--open-folder',('"' + $fixture.FullName + '"')) -WorkingDirectory (Split-Path $Candidate) -PassThru
try {
    $hwnd=Wait-Until { $app.Refresh(); if ($app.MainWindowHandle -ne [IntPtr]::Zero) { $app.MainWindowHandle } } 'MTT main window' 55
    [ArgusDesktopProbe]::ShowWindowAsync($hwnd,9) | Out-Null
    [ArgusDesktopProbe]::SetWindowPos($hwnd,[IntPtr](-1),22,22,940,700,0x0040) | Out-Null
    [ArgusDesktopProbe]::SetForegroundWindow($hwnd) | Out-Null
    Start-Sleep -Seconds 2
    Write-Host "Actual MTT DPI: $([ArgusDesktopProbe]::GetDpiForWindow($hwnd))"
    Capture '00-explorer-before'
    Open-Argus
    $dialog=Wait-Until {
        $h=[ArgusDesktopProbe]::GetForegroundWindow()
        if ($h -ne $hwnd -and [ArgusDesktopProbe]::Pid($h) -eq $app.Id) { $h }
    } 'MTT file picker'
    [Windows.Forms.SendKeys]::SendWait($argus)
    [Windows.Forms.SendKeys]::SendWait('{ENTER}')
    $child=Wait-Until { Probe-Child } 'Argus is visible and parented under MTT' 25
    Write-Host "PASS real Argus HWND ancestry and owner; child DPI $([ArgusDesktopProbe]::GetDpiForWindow($child))"
    Capture '02-mtt-first-argus'
    $argusId=[ArgusDesktopProbe]::Pid($child)

    $view=Rect $child
    [ArgusDesktopProbe]::Click([int](($view.L+$view.Rt)/2),[int]($view.T+23))
    [Windows.Forms.SendKeys]::SendWait('^f')
    [Windows.Forms.SendKeys]::SendWait('explorer')
    Start-Sleep -Milliseconds 600
    Capture '03-mtt-argus-type'

    [ArgusDesktopProbe]::SetWindowPos($hwnd,[IntPtr](-1),22,22,860,630,0x0040) | Out-Null
    $resized=Wait-Until {
        $current=Probe-Child
        if ($current) {
            $r=Rect $current
            if (($r.Rt-$r.L) -lt ($view.Rt-$view.L)-30) { $r }
        }
    } 'Argus follows MTT resize'
    Write-Host "PASS resize: $($view.Rt-$view.L)x$($view.B-$view.T) to $($resized.Rt-$resized.L)x$($resized.B-$resized.T)"
    Capture '04-mtt-argus-resized'

    $frame=Rect $hwnd
    [ArgusDesktopProbe]::Click($frame.L+65,$frame.T+18)
    Start-Sleep -Milliseconds 500
    if (Probe-Child) { throw 'Argus still covers Explorer after switching tabs' }
    if (-not (Get-Process -Id $argusId -ErrorAction SilentlyContinue)) { throw 'Argus process ended during tab hide' }
    Write-Host 'PASS Explorer switch hides Argus but leaves its process alive'
    Capture '05-explorer-after-switch'
    Click-Name 'Task Manager'
    $child=Wait-Until { Probe-Child } 'return to existing Task Manager'
    if ([ArgusDesktopProbe]::Pid($child) -ne $argusId) { throw 'Task Manager tab unexpectedly respawned' }
    Write-Host 'PASS selecting Task Manager again uses existing process'
    Click-Name 'Close Task Manager'
    $null=Wait-Until { -not (Get-Process -Id $argusId -ErrorAction SilentlyContinue) } 'owned process exits after tab close'
    Write-Host 'PASS tab close ends only the process it launched'
    Open-Argus
    $child=Wait-Until { Probe-Child } 'reopen the Task Manager tab' 25
    if ([ArgusDesktopProbe]::Pid($child) -eq $argusId) { throw 'Closing the tab did not start a new Argus instance' }
    Capture '06-mtt-argus-reopened'
    Write-Host 'PASS reopen embeds another owned instance'
} catch {
    if ($hwnd) { try { Capture 'failed-stage' } catch {} }
    throw
} finally {
    if (-not $app.HasExited) {
        $null=$app.CloseMainWindow()
        if (-not $app.WaitForExit(3500)) { $app.Kill() }
    }
    Remove-Item -LiteralPath $argus -Force -ErrorAction SilentlyContinue
}

