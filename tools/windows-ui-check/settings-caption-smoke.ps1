# Real pointer regression on the verified release executable in disposable CI.
param(
    [Parameter(Mandatory=$true)][string]$ReleaseDirectory,
    [switch]$ExpectBroken,
    [switch]$VerifyPagesOnly,
    [ValidateSet('light','dark')][string]$VerificationTheme='light',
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
    public static void Move(IntPtr hwnd,int x,int y) {
        if(GetForegroundWindow()!=hwnd || GetAncestor(WindowFromPoint(new Point {X=x,Y=y}),2)!=hwnd)
            throw new InvalidOperationException("Pointer does not belong to the verified settings window");
        if(!SetCursorPos(x,y)) throw new InvalidOperationException("Pointer move failed");
    }
    public static void Wheel(IntPtr hwnd,int x,int y,int delta) {
        Move(hwnd,x,y); Thread.Sleep(150);
        if(GetForegroundWindow()!=hwnd) throw new InvalidOperationException("Settings lost focus");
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
$state = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager\state\app_state.db'
if (Test-Path $state) { throw 'Expected a clean CI app profile.' }
$env:MTT_CAPTION_FIXTURE_STATE = $state
$env:MTT_CAPTION_PAGES_ONLY = if ($VerifyPagesOnly) { '1' } else { '0' }
$env:MTT_CAPTION_THEME = $VerificationTheme
@'
import json, os, sqlite3
from pathlib import Path
p = Path(os.environ["MTT_CAPTION_FIXTURE_STATE"])
p.parent.mkdir(parents=True, exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute("CREATE TABLE user_preferences (key TEXT PRIMARY KEY, value TEXT)")
    large = os.environ.get('MTT_CAPTION_PAGES_ONLY') == '1'
    db.executemany("INSERT INTO user_preferences VALUES (?,?)", [
        ("language","ko-KR"),("theme_mode",os.environ['MTT_CAPTION_THEME']),("interface_scale","1"),
        ("window_width","980"),("window_height","650"),("window_is_maximized","false"),
        ("minimize_to_tray","false"),("settings_window_geometry",json.dumps({"x":75.0,"y":0.0,"width":800.0 if large else 700.0,"height":620.0 if large else 460.0}))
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
    if ($VerifyPagesOnly) {
        function Find-VisibleSetting([string]$Name,[switch]$Button) {
            $root=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
            $filter=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$Name)
            foreach ($element in $root.FindAll([Windows.Automation.TreeScope]::Descendants,$filter)) {
                $b=$element.Current.BoundingRectangle
                if ($element.Current.IsOffscreen -or $b.IsEmpty) { continue }
                # A visible label in a disabled single-GPU row is still valid
                # page evidence. Only a navigation button must be enabled.
                if ($Button -and ($element.Current.ControlType -ne [Windows.Automation.ControlType]::Button -or -not $element.Current.IsEnabled)) { continue }
                return $element
            }
            return $null
        }
        function Wait-VisibleSetting([string]$Name,[switch]$Button) {
            for ($i=0;$i -lt 35;$i++) {
                $element=Find-VisibleSetting $Name -Button:$Button
                if ($element) { return $element }
                Start-Sleep -Milliseconds 200
            }
            throw "Expected visibly rendered settings UIA label '$Name'"
        }
        function Click-SettingsNav([string]$Name,[string]$VerifiedPageLabel) {
            $nav=Wait-VisibleSetting $Name -Button
            $b=$nav.Current.BoundingRectangle
            $x=[int]($b.Left+$b.Width/2); $y=[int]($b.Top+$b.Height/2)
            if ([MttSettingsCaptionProbe]::GetForegroundWindow() -ne $hwnd -or
                [MttSettingsCaptionProbe]::Hit($hwnd,$x,$y) -ne 1 -or
                -not [MttSettingsCaptionProbe]::Click($hwnd,$x,$y)) { throw "Native click failed for $Name" }
            Write-Host "Actual pointer clicked '$Name' at $x,$y, bounds=$b"
            $null=Wait-VisibleSetting $VerifiedPageLabel
            Start-Sleep -Milliseconds 650
            $null=Wait-VisibleSetting $VerifiedPageLabel
            $close=Get-SettingsClose
            if (-not $close) { throw 'Settings closed unexpectedly during page navigation.' }
            [MttSettingsCaptionProbe]::Move($hwnd,[int]($close.Left-130),[int]($close.Top+$close.Height/2))
            Start-Sleep -Milliseconds 350
        }
        function Assert-NoSmoothScroll([string]$Surface) {
            $root=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
            $names=@($root.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name })
            if ($names | Where-Object { $_ -match '부드러운 스크롤|Smooth scroll' }) { throw "Hidden smooth-scroll setting is exposed on $Surface" }
            $names | Sort-Object -Unique | Set-Content -Encoding UTF8 (Join-Path $out.FullName ($Surface+'-uia.txt'))
        }
        $null=Open-Settings
        $null=Wait-VisibleSetting '언어 및 지역'
        Start-Sleep -Milliseconds 700
        $g=Read-SettingsGeometry
        Capture-Settings 'general'
        Click-SettingsNav '모양' '테마 및 글꼴'
        Capture-Settings 'appearance'
        Click-SettingsNav '그래픽' '그래픽 렌더러'
        Assert-NoSmoothScroll 'graphics-top'
        Capture-Settings 'graphics'
        # Inspect the bottom of the Graphics page too; absence on the first
        # visible viewport alone would not prove that a control was removed.
        $client=[MttSettingsCaptionProbe]::ClientBounds($hwnd)
        $scrollX=[int]($client.Left+$g.x+300)
        $scrollY=[int]($client.Top+$g.y+$g.height*.65)
        for ($j=0;$j -lt 3;$j++) {
            [MttSettingsCaptionProbe]::Wheel($hwnd,$scrollX,$scrollY,-120)
            Start-Sleep -Milliseconds 300
            Assert-NoSmoothScroll ('graphics-scroll-'+$j)
        }
        $null=Wait-VisibleSetting '동영상 GPU'
        Capture-Settings 'graphics-bottom'
        $env:BD_SETTINGS_PROOF_DIR=$out.FullName
        $env:BD_SETTINGS_PROOF_GEOMETRY=($g | ConvertTo-Json -Compress)
        $check=@'
import json,os
from pathlib import Path
from PIL import Image,ImageChops
p=Path(os.environ['BD_SETTINGS_PROOF_DIR']); g=json.loads(os.environ['BD_SETTINGS_PROOF_GEOMETRY'])
imgs={n:Image.open(p/(n+'.png')).convert('RGB') for n in ('general','appearance','graphics')}
width,height=imgs['general'].size
# Compare content only, excluding nav highlights/cursor, outer window and title.
roi=(int(g['x']+260),int(g['y']+82),min(width-12,int(g['x']+g['width']-18)),min(height-12,int(g['y']+g['height']-18)))
assert roi[2]>roi[0]+100 and roi[3]>roi[1]+100, roi
area=(roi[2]-roi[0])*(roi[3]-roi[1]); result={}
for a,b in [('general','appearance'),('general','graphics'),('appearance','graphics')]:
    assert imgs[a].size==imgs[b].size, (a,b)
    diff=sum(max(rgb)>20 for rgb in ImageChops.difference(imgs[a].crop(roi),imgs[b].crop(roi)).getdata())
    result[a+'-vs-'+b]=diff
    assert diff>=max(1800,area*.015),(a,b,diff,area)
print('Actual content pixel differences:',result,'ROI=',roi)
(p/'distinct-pages.json').write_text(json.dumps({'region':roi,'changed_pixels':result},indent=2))
'@
        $check | python -
        if ($LASTEXITCODE) { throw 'Settings page captures do not prove distinct rendered content.' }
        $close=Get-SettingsClose
        if (-not $close -or -not [MttSettingsCaptionProbe]::Click($hwnd,[int]($close.Left+$close.Width/2),[int]($close.Top+$close.Height/2))) { throw 'Could not close verified settings pages.' }
        Start-Sleep -Milliseconds 500
        if (Get-SettingsClose) { throw 'Page verification left settings open.' }
        Write-Host 'PASS: actual pointer selected Appearance and Graphics, unique content labels and content-only pixel differences proved page changes; smooth-scroll absent including Graphic settings bottom.'
        return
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
} finally {
    if (-not $app.HasExited) {
        $null=$app.CloseMainWindow()
        if (-not $app.WaitForExit(6000)) { $app.Kill(); $app.WaitForExit() }
    }
}
