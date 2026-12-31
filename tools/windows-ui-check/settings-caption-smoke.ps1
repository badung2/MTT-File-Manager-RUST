# Real pointer regression on the verified release executable in disposable CI.
param(
    [Parameter(Mandatory=$true)][string]$ReleaseDirectory,
    [switch]$ExpectBroken,
    [switch]$AssertUpdatesHidden,
    [string]$OutputDirectory=(Join-Path $env:GITHUB_WORKSPACE 'settings-caption-proof')
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'Use only a disposable interactive CI VM.' }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing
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
    [DllImport("user32.dll")] private static extern bool GetClientRect(IntPtr hwnd,out Rect rect);
    [DllImport("user32.dll")] private static extern bool ClientToScreen(IntPtr hwnd,ref Point p);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out Point p);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int vk);
    [DllImport("dwmapi.dll")] public static extern int DwmFlush();
    public static Rect ClientBounds(IntPtr hwnd) {
        Rect r; Point p=new Point();
        if(!GetClientRect(hwnd,out r) || !ClientToScreen(hwnd,ref p)) throw new InvalidOperationException("Client geometry unavailable");
        return new Rect { Left=p.X,Top=p.Y,Right=p.X+r.Right,Bottom=p.Y+r.Bottom };
    }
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
    public static bool PointAtClient(IntPtr hwnd,int x,int y) {
        if(GetForegroundWindow()!=hwnd || GetAncestor(WindowFromPoint(new Point {X=x,Y=y}),2)!=hwnd ||
            Hit(hwnd,x,y)!=1 || GetAsyncKeyState(1)<0 || !SetCursorPos(x,y)) return false;
        Thread.Sleep(120);
        Point actual;
        return GetCursorPos(out actual) && actual.X==x && actual.Y==y && GetForegroundWindow()==hwnd &&
            GetAncestor(WindowFromPoint(actual),2)==hwnd && Hit(hwnd,x,y)==1 && GetAsyncKeyState(1)>=0;
    }
    public static bool ClickSettledClient(IntPtr hwnd,int x,int y) {
        Point actual;
        if(!GetCursorPos(out actual) || actual.X!=x || actual.Y!=y || GetForegroundWindow()!=hwnd ||
            GetAncestor(WindowFromPoint(actual),2)!=hwnd || Hit(hwnd,x,y)!=1 || GetAsyncKeyState(1)<0) return false;
        mouse_event(2,0,0,0,UIntPtr.Zero);
        try { Thread.Sleep(120); } finally { mouse_event(4,0,0,0,UIntPtr.Zero); }
        return true;
    }
    public static void ScrollSettings(IntPtr hwnd,int x,int y,int delta) {
        if(delta!=-120 && delta!=120) throw new InvalidOperationException("Expected one physical wheel notch.");
        if(GetForegroundWindow()!=hwnd || GetAncestor(WindowFromPoint(new Point {X=x,Y=y}),2)!=hwnd ||
            Hit(hwnd,x,y)!=1 || GetAsyncKeyState(1)<0 || !SetCursorPos(x,y))
            throw new InvalidOperationException("Settings scroll target not verified.");
        Thread.Sleep(120);
        Point actual;
        if(!GetCursorPos(out actual) || actual.X!=x || actual.Y!=y || GetForegroundWindow()!=hwnd ||
            GetAncestor(WindowFromPoint(actual),2)!=hwnd || Hit(hwnd,x,y)!=1 || GetAsyncKeyState(1)<0)
            throw new InvalidOperationException("Settings scroll target changed.");
        mouse_event(0x0800,0,0,delta,UIntPtr.Zero);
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
        if(!SetCursorPos(x,y)) throw new InvalidOperationException("Cannot position pointer");
        Thread.Sleep(300);
        if(GetForegroundWindow()!=hwnd || Hit(hwnd,x,y)!=1 || GetAsyncKeyState(1)<0)
            throw new InvalidOperationException("Header did not retain client hit-test and unpressed input");
        mouse_event(2,0,0,0,UIntPtr.Zero);
        try {
            // Keep the press at its verified origin through at least a rendered
            // frame; do not send the first move in the same input batch as down.
            Thread.Sleep(160);
            if(GetAsyncKeyState(1)>=0) throw new InvalidOperationException("Mouse-down not held");
            for(int i=1;i<=16;i++) {
                if(GetForegroundWindow()!=hwnd || GetAsyncKeyState(1)>=0)
                    throw new InvalidOperationException("Lost settings drag capture");
                if(!SetCursorPos(x+dx*i/16,y+dy*i/16)) throw new InvalidOperationException("Drag pointer move failed");
                Thread.Sleep(55);
            }
            Point actual;
            if(!GetCursorPos(out actual) || actual.X!=x+dx || actual.Y!=y+dy)
                throw new InvalidOperationException("Settings drag did not reach its input endpoint");
            Thread.Sleep(180);
        } finally { mouse_event(4,0,0,0,UIntPtr.Zero); }
    }
}
'@
$null = [MttSettingsCaptionProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
$out=New-Item -ItemType Directory -Path $OutputDirectory -Force
$matches = @(Get-ChildItem -LiteralPath $ReleaseDirectory -Filter 'mtt-file-manager.exe' -Recurse -File)
if ($matches.Count -ne 1) { throw 'Expected one release executable.' }
if ($AssertUpdatesHidden) {
    # Rust's update client uses fixed ASCII endpoint strings. Prove the exact
    # packaged program is not a legacy update-enabled executable.
    . (Join-Path $PSScriptRoot '..\..\installer\assert-no-upstream-updates.ps1')
    Assert-BdNoUpstreamUpdateClient $matches[0].FullName
    Write-Host "Exact update-free candidate SHA-256: $((Get-FileHash -LiteralPath $matches[0].FullName).Hash)"
}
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
        ("minimize_to_tray","false"),("updates_check_on_startup","true"),("settings_window_geometry",json.dumps({"x":75.0,"y":0.0,"width":700.0,"height":460.0}))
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
    function Capture-Settings([string]$Name) {
        if ([MttSettingsCaptionProbe]::GetForegroundWindow() -ne $hwnd) { throw 'Settings not foreground at capture.' }
        $null=[MttSettingsCaptionProbe]::DwmFlush()
        $client=[MttSettingsCaptionProbe]::ClientBounds($hwnd)
        $screen=[Windows.Forms.Screen]::FromHandle($hwnd).Bounds
        $visible=[Drawing.Rectangle]::Intersect($screen,[Drawing.Rectangle]::FromLTRB($client.Left,$client.Top,$client.Right,$client.Bottom))
        if ($visible.IsEmpty) { throw 'Settings client not visible on desktop.' }
        $bitmap=[Drawing.Bitmap]::new($visible.Width,$visible.Height)
        $graphics=[Drawing.Graphics]::FromImage($bitmap)
        try {
            $graphics.CopyFromScreen($visible.Left,$visible.Top,0,0,$visible.Size)
            $bitmap.Save((Join-Path $out.FullName ($Name+'.png')),[Drawing.Imaging.ImageFormat]::Png)
        } finally { $graphics.Dispose(); $bitmap.Dispose() }
    }
    function Read-SettingsGeometry {
        $code=@'
import os,sqlite3
from pathlib import Path
uri=Path(os.environ['MTT_CAPTION_FIXTURE_STATE']).resolve().as_uri()+'?mode=ro'
with sqlite3.connect(uri,uri=True) as db:
    value=db.execute("SELECT value FROM user_preferences WHERE key='settings_window_geometry'").fetchone()
    if not value: raise RuntimeError('missing persisted settings geometry')
    print(value[0])
'@
        $json=$code | python -
        if ($LASTEXITCODE) { throw 'Could not read fixture geometry.' }
        return ($json | ConvertFrom-Json)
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
    Start-Sleep -Milliseconds 500
    Capture-Settings '01-overlap-before-close'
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
    # Let the reopen frame restore the saved geometry and the subsequent frame
    # enable movement. Capture the actual position and client dimensions rather
    # than assuming a fixed 65px of vertical room on every hosted desktop.
    Start-Sleep -Milliseconds 900
    $close2=Get-SettingsClose
    if (-not $close2) { throw 'Settings reopened but no stable close control.' }
    $g=Read-SettingsGeometry
    $client=[MttSettingsCaptionProbe]::ClientBounds($hwnd)
    $clientW=$client.Right-$client.Left; $clientH=$client.Bottom-$client.Top
    Write-Host "Saved settings geometry x=$($g.x),y=$($g.y),w=$($g.width),h=$($g.height); client=${clientW}x${clientH}; close=$close2"
    # Seed uses 100% UI scale. Get actual close position to sanity-check that
    # the saved geometry describes the current window, not an older frame.
    $gRight=$client.Left+$g.x+$g.width
    if ([Math]::Abs($gRight-$close2.Right) -gt 100) { throw 'Persisted popup geometry is inconsistent with the visible control.' }
    $headX=[int]($close2.Left-160)
    $headY=[int]($close2.Top+$close2.Height/2)
    if ([MttSettingsCaptionProbe]::Hit($hwnd,$headX,$headY) -ne 1) { throw 'Settings title drag cannot receive normal client input.' }
    $dx=0; $dy=0
    if ($clientW-($g.x+$g.width) -ge 50) { $dx=[int][Math]::Min(65,$clientW-($g.x+$g.width)-10) }
    elseif ($g.x -ge 50) { $dx=-[int][Math]::Min(65,$g.x-10) }
    if ($clientH-($g.y+$g.height) -ge 50) { $dy=[int][Math]::Min(65,$clientH-($g.y+$g.height)-10) }
    elseif ($g.y -ge 50) { $dy=-[int][Math]::Min(65,$g.y-10) }
    if ($dx -eq 0 -and $dy -eq 0) { throw 'Neither axis has room for a meaningful popup drag; fixture inconclusive.' }
    Capture-Settings '02-before-drag'
    Write-Host "Drag from $headX,$headY by $dx,$dy"
    [MttSettingsCaptionProbe]::Drag($hwnd,$headX,$headY,$dx,$dy)
    Start-Sleep -Milliseconds 750
    $rootAfter=Get-Bounds
    $moved=Get-SettingsClose
    Capture-Settings '03-after-drag'
    $afterGeometry=Read-SettingsGeometry
    [pscustomobject]@{Before=$g;After=$afterGeometry;Requested=[pscustomobject]@{X=$dx;Y=$dy};BeforeClose=$close2.ToString();AfterClose=if($moved){$moved.ToString()}else{'none'};Client=[pscustomobject]@{Width=$clientW;Height=$clientH}} | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 (Join-Path $out.FullName 'geometry.json')
    if (-not $moved) { throw 'Settings title drag hid the overlay.' }
    $actualDx=$moved.Left-$close2.Left; $actualDy=$moved.Top-$close2.Top
    Write-Host "Observed popup move=$actualDx,$actualDy"
    if (($dx -ne 0 -and $actualDx*[Math]::Sign($dx) -lt 30) -or
        ($dy -ne 0 -and $actualDy*[Math]::Sign($dy) -lt 30)) {
        throw "Settings title drag failed: requested $dx,$dy; observed $actualDx,$actualDy; before $close2, after $moved."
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
    if ($AssertUpdatesHidden) {
        function Get-VisibleExact([string]$Name) {
            $root=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
            $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$Name)
            @($root.FindAll([Windows.Automation.TreeScope]::Descendants,$condition) | Where-Object {
                -not $_.Current.IsOffscreen -and -not $_.Current.BoundingRectangle.IsEmpty
            })
        }
        function Assert-NoUpdateControls {
            foreach ($name in @('업데이트','BD Explorer 시작 시 업데이트 확인','업데이트 확인','업데이트 다운로드','업데이트 세부 정보 보기','Updates','Check for updates','Download update')) {
                if (@(Get-VisibleExact $name).Count -ne 0) { throw "Update control is visible despite disabled feature: $name" }
            }
        }
        # AccessKit can expose the last sidebar row while its center is clipped by
        # the settings body's scroll viewport. Derive the actual modal clip from
        # its saved dimensions and native-coordinate close rectangle. The fixture
        # has 100% interface scale; title_bar.rs fixes X at 32 x 28, 28pt from
        # the right edge, on the 48pt header. The frame contributes 1pt stroke.
        $null=Open-Settings
        Start-Sleep -Milliseconds 700
        $closeAbout=Get-SettingsClose
        if (-not $closeAbout) { throw 'About fixture settings not visible.' }
        $gAbout=Read-SettingsGeometry
        $scale=$closeAbout.Height/28.0
        if ($scale -le 0 -or [Math]::Abs($closeAbout.Width-32*$scale) -gt 2) { throw 'Unexpected settings title scale.' }
        $modalRight=$closeAbout.Right+13*$scale
        $modalLeft=$modalRight-$gAbout.width*$scale
        $modalTop=$closeAbout.Top-11*$scale
        $modalBottom=$modalTop+$gAbout.height*$scale
        $bodyTop=$modalTop+50*$scale
        $bodyBottom=$modalBottom-2*$scale
        $sidebarRight=$modalLeft+221*$scale
        $client=[MttSettingsCaptionProbe]::ClientBounds($hwnd)
        if ($modalLeft -lt $client.Left-2 -or $modalTop -lt $client.Top-2 -or $modalRight -gt $client.Right+2 -or $modalBottom -gt $client.Bottom+2 -or $bodyBottom-$bodyTop -lt 150*$scale) { throw 'About fixture modal clip does not fit the actual client.' }
        Write-Host "Actual About fixture modal LTRB=$modalLeft,$modalTop,$modalRight,$modalBottom, body=$bodyTop..$bodyBottom, sidebar right=$sidebarRight"
        function Get-SettingsBodyExact([string]$Name,[string]$Pane) {
            @(Get-VisibleExact $Name | Where-Object {
                $r=$_.Current.BoundingRectangle
                $insideY=$r.Top -ge $bodyTop -and $r.Bottom -le $bodyBottom
                if ($Pane -eq 'sidebar') {
                    $insideY -and $r.Left -ge $modalLeft -and $r.Right -le $sidebarRight -and $r.Height -ge 34*$scale -and $_.Current.IsEnabled -and $_.Current.ControlType -eq [Windows.Automation.ControlType]::Button
                } else {
                    $insideY -and $r.Left -gt $sidebarRight -and $r.Right -le $modalRight
                }
            })
        }
        # Real wheel movement on a safe fixed point in the known left scroll
        # pane, independent of a stale partially visible navigation item.
        $leftX=[int]($modalLeft+110*$scale);$leftY=[int]($bodyTop+100*$scale)
        Capture-Settings '04a-about-initial-navigation'
        try {
            $about=@()
            for ($j=0;$j -le 8;$j++) {
                $about=@(Get-SettingsBodyExact '정보' 'sidebar')
                if ($about.Count -eq 1) { break }
                if ($j -eq 8) { throw 'Actual About sidebar row stayed clipped after real wheel scrolling.' }
                [MttSettingsCaptionProbe]::ScrollSettings($hwnd,$leftX,$leftY,-120)
                Start-Sleep -Milliseconds 350
            }
            $r=$about[0].Current.BoundingRectangle
            $ax=[int]($r.Left+$r.Width/2);$ay=[int]($r.Top+$r.Height/2)
            if (-not [MttSettingsCaptionProbe]::PointAtClient($hwnd,$ax,$ay)) { throw 'About sidebar pointer not physically positioned over client.' }
            # At least two actual settled UI frames after moving the pointer;
            # reject any stale bounds rather than repeatedly click.
            Start-Sleep -Milliseconds 350
            $aboutNow=@(Get-SettingsBodyExact '정보' 'sidebar')
            if ($aboutNow.Count -ne 1 -or $aboutNow[0].Current.BoundingRectangle -ne $r) { throw 'About sidebar geometry changed under the pointer.' }
            Capture-Settings '04b-about-before-real-click'
            $aboutNow=@(Get-SettingsBodyExact '정보' 'sidebar')
            if ($aboutNow.Count -ne 1 -or $aboutNow[0].Current.BoundingRectangle -ne $r -or -not [MttSettingsCaptionProbe]::ClickSettledClient($hwnd,$ax,$ay)) { throw 'About sidebar did not receive one real click at its stable visible location.' }
            Write-Host "Actual About row fully within clip: $r; physical click $ax,$ay."
            Start-Sleep -Milliseconds 500
            Capture-Settings '04c-about-after-real-click'
            # Scroll the OUTER settings body to the top from the same safe left
            # point. About uses its own right content scroll surface, so the
            # sidebar wheel does not hide the top of the About card.
            for ($j=0;$j -lt 4;$j++) {
                [MttSettingsCaptionProbe]::ScrollSettings($hwnd,$leftX,$leftY,120)
                Start-Sleep -Milliseconds 250
            }
            $version=@()
            for ($j=0;$j -lt 20;$j++) {
                Start-Sleep -Milliseconds 200
                $version=@(Get-SettingsBodyExact '버전' 'content')
                if ($version.Count -eq 1 -and @(Get-SettingsBodyExact '저장소' 'content').Count -eq 1) { break }
            }
            if ($version.Count -ne 1 -or @(Get-SettingsBodyExact '저장소' 'content').Count -ne 1) { throw 'Actual About content did not open.' }
            Start-Sleep -Milliseconds 500
            if (@(Get-SettingsBodyExact '버전' 'content').Count -ne 1 -or @(Get-SettingsBodyExact '저장소' 'content').Count -ne 1) { throw 'About content changed before the visual capture.' }
            Assert-NoUpdateControls
            Capture-Settings '04-about-no-updates-top'
            $r=$version[0].Current.BoundingRectangle
            $scrollX=[int]($r.Left+$r.Width/2);$scrollY=[int]($r.Top+$r.Height/2)
            # Inspect the entire small About page, not just its initially visible top.
            for ($j=0;$j -lt 6;$j++) {
                [MttSettingsCaptionProbe]::ScrollSettings($hwnd,$scrollX,$scrollY,-120)
                Start-Sleep -Milliseconds 200
                Assert-NoUpdateControls
            }
            Start-Sleep -Milliseconds 500
            if (@(Get-SettingsBodyExact '서드파티' 'content').Count -ne 1) { throw 'Could not prove the final About content is reachable.' }
            Assert-NoUpdateControls
            Capture-Settings '05-about-no-updates-bottom'
        } catch {
            Capture-Settings '99-about-failure'
            # Only fixture application descendants, useful if a clipped or stale
            # accessibility node appears again; retain exact names and bounds.
            $root=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
            $root.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition) | ForEach-Object {
                if ($_.Current.Name -in @('정보','버전','저장소','서드파티','업데이트','일반')) {
                    [pscustomobject]@{Name=$_.Current.Name;Bounds=$_.Current.BoundingRectangle.ToString();Offscreen=$_.Current.IsOffscreen;Type=$_.Current.ControlType.ProgrammaticName}
                }
            } | ConvertTo-Json -Depth 3 | Set-Content -Encoding UTF8 (Join-Path $out.FullName 'about-failure-uia.json')
            throw
        }
        Write-Host 'PASS: actual About top and final third-party legal row visible with no update controls; fixed upstream endpoint absent in exact executable.'
    }
} finally {
    if (-not $app.HasExited) {
        $null=$app.CloseMainWindow()
        if (-not $app.WaitForExit(6000)) { $app.Kill(); $app.WaitForExit() }
    }
}
if ($AssertUpdatesHidden) {
    @'
import os, sqlite3
from pathlib import Path
uri=Path(os.environ['MTT_CAPTION_FIXTURE_STATE']).resolve().as_uri()+'?mode=ro'
with sqlite3.connect(uri,uri=True) as db:
    actual=db.execute("SELECT value FROM user_preferences WHERE key='updates_check_on_startup'").fetchone()
    assert actual == ('true',), f'Existing update preference unexpectedly changed: {actual!r}'
print('PASS: existing startup update preference remains true without being acted on.')
'@ | python -
    if ($LASTEXITCODE) { throw 'Existing preference was not preserved.' }
}
