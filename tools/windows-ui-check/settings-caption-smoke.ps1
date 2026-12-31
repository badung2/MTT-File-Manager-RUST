# Real pointer regression on the verified release executable in disposable CI.
param(
    [Parameter(Mandatory=$true)][string]$ReleaseDirectory,
    [switch]$ExpectBroken
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'Use only a disposable interactive CI VM.' }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
Add-Type @'
using System;
using System.Text;
using System.Threading;
using System.Runtime.InteropServices;
public static class MttSettingsCaptionProbe {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left,Top,Right,Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X,Y; }
    private delegate bool Callback(IntPtr hwnd,IntPtr data);
    [DllImport("user32.dll")] private static extern bool EnumWindows(Callback callback,IntPtr data);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr hwnd,int attribute,out uint val,int size);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] private static extern int GetWindowText(IntPtr hwnd,StringBuilder text,int size);
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hwnd,int command);
    public static string Title(IntPtr hwnd) { var title=new StringBuilder(512); GetWindowText(hwnd,title,title.Capacity); return title.ToString(); }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd,out Rect rect);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hwnd,IntPtr after,int x,int y,int w,int h,uint flags);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr hwnd,uint flags);
    [DllImport("user32.dll")] private static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] private static extern void mouse_event(uint flags,uint dx,uint dy,int data,UIntPtr extra);
    [DllImport("user32.dll", EntryPoint="SendMessageTimeoutW")]
    private static extern IntPtr SendMessageTimeout(IntPtr hwnd,uint msg,IntPtr wparam,IntPtr lparam,uint flags,uint timeout,out IntPtr result);
    public static IntPtr MainWindow(uint owner) {
        var result=IntPtr.Zero;
        EnumWindows((hwnd,_) => {
            uint pid,cloaked;
            GetWindowThreadProcessId(hwnd,out pid);
            if(pid!=owner || !IsWindowVisible(hwnd) ||
               (DwmGetWindowAttribute(hwnd,14,out cloaked,4)==0 && cloaked!=0)) return true;
            var title=new StringBuilder(512); GetWindowText(hwnd,title,title.Capacity);
            if(!(title.ToString().Contains("BD Explorer") || title.ToString().Contains("MTT File Manager"))) return true;
            result=hwnd; return false;
        },IntPtr.Zero);
        return result;
    }
    public static int Hit(IntPtr hwnd,int x,int y) {
        IntPtr result;
        var coordinates=new IntPtr((y << 16) | (x & 0xffff));
        if(SendMessageTimeout(hwnd,0x84,IntPtr.Zero,coordinates,2,1000,out result)==IntPtr.Zero)
            throw new InvalidOperationException("WM_NCHITTEST timed out.");
        return result.ToInt32();
    }
    public static bool Click(IntPtr hwnd,int x,int y) {
        if(GetAncestor(WindowFromPoint(new Point {X=x,Y=y}),2)!=hwnd) return false;
        SetCursorPos(x,y); Thread.Sleep(90);
        mouse_event(2,0,0,0,UIntPtr.Zero); Thread.Sleep(80); mouse_event(4,0,0,0,UIntPtr.Zero);
        return true;
    }
    public static bool Focus(IntPtr hwnd) {
        SetWindowPos(hwnd,new IntPtr(-1),0,0,0,0,0x0013);
        Thread.Sleep(700);
        Rect rect;
        if(!GetWindowRect(hwnd,out rect)) return false;
        if(!Click(hwnd,rect.Left+(rect.Right-rect.Left)*3/4,rect.Top+(rect.Bottom-rect.Top)*3/4)) return false;
        Thread.Sleep(350);
        return GetForegroundWindow()==hwnd;
    }
    public static void Drag(IntPtr hwnd,int x,int y,int dx,int dy) {
        if(GetAncestor(WindowFromPoint(new Point {X=x,Y=y}),2)!=hwnd || GetForegroundWindow()!=hwnd)
            throw new InvalidOperationException("Settings drag target not verified.");
        SetCursorPos(x,y); Thread.Sleep(150); mouse_event(2,0,0,0,UIntPtr.Zero);
        try {
            for(int i=1;i<=12;i++) { SetCursorPos(x+dx*i/12,y+dy*i/12); Thread.Sleep(40); }
        } finally { mouse_event(4,0,0,0,UIntPtr.Zero); }
    }
}
'@
$null = [MttSettingsCaptionProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
$matches = @(Get-ChildItem -LiteralPath $ReleaseDirectory -Filter 'mtt-file-manager.exe' -Recurse -File)
if ($matches.Count -ne 1) { throw 'Expected one release executable.' }
$state = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager\state\app_state.db'
if (Test-Path $state) { throw 'Expected a clean CI app profile.' }
$env:MTT_CAPTION_FIXTURE_STATE = $state
@'
import json, os, sqlite3
from pathlib import Path
p = Path(os.environ["MTT_CAPTION_FIXTURE_STATE"])
p.parent.mkdir(parents=True, exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute("CREATE TABLE user_preferences (key TEXT PRIMARY KEY, value TEXT)")
    db.executemany("INSERT INTO user_preferences VALUES (?,?)", [
        ("language","ko-KR"),("theme_mode","light"),("interface_scale","1"),
        ("window_width","980"),("window_height","650"),("window_is_maximized","false"),
        ("minimize_to_tray","false"),("settings_window_geometry",json.dumps({"x":75.0,"y":0.0,"width":700.0,"height":460.0}))
    ])
'@ | python -
if ($LASTEXITCODE) { throw 'Could not create settings fixture profile.' }
$fixture = (New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ('MTT-Caption-'+[guid]::NewGuid().ToString('N')))).FullName
$app = Start-Process -FilePath $matches[0].FullName -ArgumentList @('--open-folder',('"{0}"' -f $fixture)) -WorkingDirectory $matches[0].DirectoryName -PassThru
try {
    $hwnd=[IntPtr]::Zero
    for ($i=0;$i -lt 45;$i++) {
        if ($app.HasExited) { throw 'MTT exited before root window appeared.' }
        $hwnd=[MttSettingsCaptionProbe]::MainWindow([uint32]$app.Id)
        if ($hwnd -ne [IntPtr]::Zero) { break }
        Start-Sleep -Seconds 1
    }
    if ($hwnd -eq [IntPtr]::Zero) { throw 'No actual MTT root window.' }
    $null=[MttSettingsCaptionProbe]::ShowWindowAsync($hwnd,3)
    $ws=New-Object -ComObject WScript.Shell
    for ($retry=0;$retry -lt 4;$retry++) {
        $foreground=[MttSettingsCaptionProbe]::GetForegroundWindow()
        if ($foreground -eq $hwnd) { break }
        if ([MttSettingsCaptionProbe]::Title($foreground) -eq 'Microsoft account') {
            $null=[MttSettingsCaptionProbe]::ShowWindowAsync($foreground,6)
        }
        $null=$ws.AppActivate($app.Id)
        $null=[MttSettingsCaptionProbe]::SetForegroundWindow($hwnd)
        Start-Sleep -Milliseconds 700
    }
    if ([MttSettingsCaptionProbe]::GetForegroundWindow() -ne $hwnd -and
        -not [MttSettingsCaptionProbe]::Focus($hwnd)) { throw 'Cannot focus verified MTT root window.' }
    Start-Sleep -Milliseconds 800

    function Get-Bounds {
        $rect=New-Object MttSettingsCaptionProbe+Rect
        if (-not [MttSettingsCaptionProbe]::GetWindowRect($hwnd,[ref]$rect)) { throw 'No window bounds.' }
        return $rect
    }
    function Get-SettingsClose {
        $root=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
        $rootBounds=$root.Current.BoundingRectangle
        foreach ($name in @('닫기','Close')) {
            $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$name)
            foreach ($element in $root.FindAll([Windows.Automation.TreeScope]::Descendants,$condition)) {
                $r=$element.Current.BoundingRectangle
                if (-not $r.IsEmpty -and -not $element.Current.IsOffscreen -and
                    $element.Current.IsEnabled -and $r.Width -le 50 -and $r.Height -le 50 -and
                    $r.Left -gt ($rootBounds.Left+300) -and $r.Right -lt ($rootBounds.Right-80)) {
                    return $r
                }
            }
        }
        return $null
    }
    function Open-Settings {
        if ([MttSettingsCaptionProbe]::GetForegroundWindow() -ne $hwnd) { throw 'Focus changed; refusing to send shortcut.' }
        [Windows.Forms.SendKeys]::SendWait('^,')
        for ($j=0;$j -lt 24;$j++) {
            $r=Get-SettingsClose
            if ($r) { return $r }
            Start-Sleep -Milliseconds 250
        }
        throw 'No visible, enabled settings close button.'
    }
    $rootBefore=Get-Bounds
    # Record native top-strip hit-test values before opening the modal.
    $captionPoints=[Collections.Generic.List[object]]::new()
    for ($x=$rootBefore.Left+260;$x -lt $rootBefore.Right-143;$x+=10) {
        for ($y=$rootBefore.Top+10;$y -lt $rootBefore.Top+35;$y+=3) {
            if ([MttSettingsCaptionProbe]::Hit($hwnd,$x,$y) -eq 2) {
                $captionPoints.Add(@{X=$x;Y=$y})
            }
        }
    }
    if (-not $captionPoints.Count) { throw 'Fixture has no native title-strip caption hit region.' }
    $close=Open-Settings
    $cx=[int]($close.Left+$close.Width/2)
    $cy=[int]($close.Top+$close.Height/2)
    $overlap=@($captionPoints | Where-Object {
        $_.X -ge $close.Left+3 -and $_.X -le $close.Right-3 -and
        $_.Y -ge $close.Top+3 -and $_.Y -le $close.Bottom-3
    })
    if (-not $overlap.Count) { throw "Fixture did not overlap native title strip with close rectangle $close." }
    $sample=$overlap[0]
    $hit=[MttSettingsCaptionProbe]::Hit($hwnd,$sample.X,$sample.Y)
    $centerHit=[MttSettingsCaptionProbe]::Hit($hwnd,$cx,$cy)
    Write-Host "Close rectangle $close; overlapped control hit-test before modal HTCAPTION=2, during modal=$hit; center hit=$centerHit."
    if ($ExpectBroken) {
        if ($hit -ne 2) { throw 'Known baseline symptom not reproduced.' }
        Write-Host 'Baseline reproduced: native caption intercepts a point inside the visible settings X control.'
        return
    }
    foreach ($p in $overlap) {
        if ([MttSettingsCaptionProbe]::Hit($hwnd,$p.X,$p.Y) -ne 1) {
            throw 'A visible settings close point still receives non-client hit.'
        }
    }
    if ($centerHit -ne 1 -or -not [MttSettingsCaptionProbe]::Click($hwnd,$cx,$cy)) {
        throw 'Settings center close did not receive its real pointer click.'
    }
    Start-Sleep -Milliseconds 550
    if (Get-SettingsClose) { throw 'Settings X center click did not close the modal.' }
    if ([MttSettingsCaptionProbe]::Hit($hwnd,$sample.X,$sample.Y) -ne 2) {
        throw 'Root native caption was not restored after settings closed.'
    }
    $close2=Open-Settings
    $headX=[int]($close2.Left-160)
    $headY=[int]($close2.Top+$close2.Height/2)
    if ([MttSettingsCaptionProbe]::Hit($hwnd,$headX,$headY) -ne 1) { throw 'Settings title drag cannot receive normal client input.' }
    [MttSettingsCaptionProbe]::Drag($hwnd,$headX,$headY,25,65)
    Start-Sleep -Milliseconds 650
    $rootAfter=Get-Bounds
    $moved=Get-SettingsClose
    if (-not $moved -or $moved.Top-$close2.Top -lt 30) {
        throw "Settings title drag failed to move the overlay: before $close2, after $moved."
    }
    if ($rootBefore.Left -ne $rootAfter.Left -or $rootBefore.Top -ne $rootAfter.Top -or
        $rootBefore.Right -ne $rootAfter.Right -or $rootBefore.Bottom -ne $rootAfter.Bottom) {
        throw 'Settings drag moved the underlying root window.'
    }
    if (-not [MttSettingsCaptionProbe]::Click($hwnd,[int]($moved.Left+$moved.Width/2),[int]($moved.Top+4))) {
        throw 'Upper edge click did not reach the moved settings X.'
    }
    Start-Sleep -Milliseconds 500
    if (Get-SettingsClose) { throw 'Settings upper edge click did not close the modal.' }
    Write-Host 'PASS: former overlapped X points client hit-test, center click and upper edge click close; root caption restores, settings dragged independently inside fixed root.'
} finally {
    if (-not $app.HasExited) {
        $null=$app.CloseMainWindow()
        if (-not $app.WaitForExit(6000)) { $app.Kill(); $app.WaitForExit() }
    }
}
