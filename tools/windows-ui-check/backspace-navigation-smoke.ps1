# Run real Backspace history and text-input proof on a disposable Windows Actions runner.
# All navigation uses OS keyboard events or a physical foreground click; no WM_COMMAND or app internals.
param([Parameter(Mandatory=$true)][string]$Candidate)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP -or -not $env:GITHUB_WORKSPACE) {
    throw 'Run this native keyboard smoke on a disposable GitHub Actions runner.'
}
Add-Type -AssemblyName @('UIAutomationClient','UIAutomationTypes','System.Drawing','System.Windows.Forms')
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
public static class TypeaheadNative {
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("dwmapi.dll")] public static extern int DwmFlush();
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
    public static bool OwnPoint(IntPtr hwnd, int x, int y) {
        return GetAncestor(WindowFromPoint(new Point { X=x,Y=y }), 2)==hwnd;
    }
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] private static extern IntPtr GetKeyboardLayout(uint thread);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] private static extern IntPtr LoadKeyboardLayout(string layout, uint flags);
    [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint mapType);
    [DllImport("imm32.dll")] private static extern bool ImmIsIME(IntPtr layout);
    [DllImport("imm32.dll")] private static extern IntPtr ImmGetDefaultIMEWnd(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam, uint flags, uint timeout, out IntPtr result);
    public static int Language(IntPtr hwnd) {
        uint pid;
        return (int)(GetKeyboardLayout(GetWindowThreadProcessId(hwnd,out pid)).ToInt64() & 0xffff);
    }
    public static bool IsIME(IntPtr hwnd) {
        uint pid;
        return ImmIsIME(GetKeyboardLayout(GetWindowThreadProcessId(hwnd,out pid)));
    }
    public static bool RequestLanguage(IntPtr hwnd, string language) {
        IntPtr layout=LoadKeyboardLayout(language,0);
        return layout!=IntPtr.Zero && PostMessage(hwnd,0x0050,IntPtr.Zero,layout);
    }
    public static int ConversionMode(IntPtr hwnd) {
        var ime=ImmGetDefaultIMEWnd(hwnd);
        if (ime==IntPtr.Zero) return -1;
        IntPtr result;
        var ok=SendMessageTimeout(ime,0x0283,new IntPtr(1),IntPtr.Zero,2,800,out result);
        return ok==IntPtr.Zero ? -1 : result.ToInt32();
    }
    [DllImport("user32.dll")] private static extern bool ClientToScreen(IntPtr hwnd, ref Point pos);
    public static Point ClientPoint(IntPtr hwnd,int x,int y) {
        var pos=new Point { X=x,Y=y };
        if(!ClientToScreen(hwnd,ref pos))throw new InvalidOperationException("No client coordinates");
        return pos;
    }
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, int data, UIntPtr extra);
}
'@
$null = [TypeaheadNative]::SetThreadDpiAwarenessContext([IntPtr](-4))

$fixture=New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ('BD-Explorer-Backspace-'+[guid]::NewGuid().ToString('N')))
$folderA=New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'A')
$branch=New-Item -ItemType Directory -Path (Join-Path $folderA.FullName 'Branch')
$folderB=New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'B')
foreach($path in @((Join-Path $folderA.FullName 'Anchor.txt'),(Join-Path $branch.FullName 'ChildOnly.txt'),
    (Join-Path $folderB.FullName 'SiblingOnly.txt'),(Join-Path $folderB.FullName 'ab0-prefix.txt'),(Join-Path $folderB.FullName 'abc-target.txt'))){
    [IO.File]::WriteAllText($path,'Synthetic Backspace proof')
}
$beforeFiles=@(Get-ChildItem -LiteralPath $fixture.FullName -Recurse -File | Sort-Object FullName | ForEach-Object { $_.FullName+'|'+(Get-FileHash -LiteralPath $_.FullName).Hash })
$rootApp=@(Get-ChildItem -LiteralPath $Candidate -Recurse -File | Where-Object {$_.Name -in @('mtt-file-manager.exe','BDExplorer.exe')})
if ($rootApp.Count -ne 1) { throw 'Expected exactly one candidate executable.' }
$exe=$rootApp[0].FullName
$profile=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager'
$state=Join-Path $profile 'state\app_state.db'
if(Test-Path $state){throw 'Expected a clean runner profile.'}
$env:MTT_FIXTURE_STATE=$state
$seed=@'
import os,sqlite3,json
from pathlib import Path
p=Path(os.environ["MTT_FIXTURE_STATE"])
p.parent.mkdir(parents=True,exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute("CREATE TABLE user_preferences (key TEXT PRIMARY KEY,value TEXT)")
    db.executemany("INSERT INTO user_preferences VALUES (?,?)", [
        ("language","en"),("theme_mode","light"),("view_mode","list"),
        ("type_to_search","false"),("diagnostic_mode","true"),
        ("interface_scale","1"),("list_stripes_enabled","false"),("show_preview_panel","false"),
        ("hover_preview","false"),("dual_panel_enabled","false"),("minimize_to_tray","false"),
        ("window_is_maximized","true"),("remember_last_workspace","false"),("hide_command_bar","false"),
    ])
    def cols(names):
        return {"columns":[{"id":name,"visible":True,"width":300.0 if name=="Name" else 160.0} for name in names]}
    layout={"files":cols(["Name","Date","Type","Size"]),"computer":cols(["Name","TotalSpace","FreeSpace"]),"recycle_bin":cols(["Name","Date","Type","Size"])}
    db.execute("INSERT INTO user_preferences VALUES ('list_columns',?)",(json.dumps(layout),))
'@
$seedPath=Join-Path $env:RUNNER_TEMP ('BD-Explorer-backspace-seed-'+[guid]::NewGuid().ToString('N')+'.py')
[IO.File]::WriteAllText($seedPath,$seed,[Text.UTF8Encoding]::new($false))
try { & python.exe $seedPath; if($LASTEXITCODE){throw 'Could not seed disposable fixture.'} }
finally { Remove-Item -LiteralPath $seedPath -Force }
$out=New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE 'backspace-navigation-proof') -Force
$proof=[ordered]@{appSha256=(Get-FileHash -LiteralPath $exe).Hash;os=(Get-CimInstance Win32_OperatingSystem).Caption;dpi=$null;steps=[ordered]@{};selections=[ordered]@{};error=$null}
$ws=New-Object -ComObject WScript.Shell
function Find-Element {
    param($Root,[string]$Name)
    $condition = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::NameProperty,$Name
    )
    $Root.FindFirst([Windows.Automation.TreeScope]::Descendants,$condition)
}

function Ensure-Foreground([IntPtr]$Handle,[int]$ProcessId) {
    for ($i=0;$i -lt 5;$i++) {
        if ([TypeaheadNative]::GetForegroundWindow() -eq $Handle) { return }
        $old = [TypeaheadNative]::GetForegroundWindow()
        if ([TypeaheadNative]::Title($old) -eq 'Microsoft account') {
            $null = [TypeaheadNative]::ShowWindowAsync($old,6)
        }
        $null = $ws.AppActivate($ProcessId)
        $null = [TypeaheadNative]::SetForegroundWindow($Handle)
        Start-Sleep -Milliseconds 400
    }
    if ([TypeaheadNative]::GetForegroundWindow() -ne $Handle) {
        $target = New-Object TypeaheadNative+Rect
        if (-not [TypeaheadNative]::GetWindowRect($Handle,[ref]$target)) { throw 'Missing MTT bounds' }
        $screen = [Windows.Forms.Screen]::FromHandle($Handle).WorkingArea
        $visible = [Drawing.Rectangle]::Intersect($screen,[Drawing.Rectangle]::FromLTRB($target.Left,$target.Top,$target.Right,$target.Bottom))
        $null = [TypeaheadNative]::ForegroundByClick($Handle,[int]($visible.Left + .65*$visible.Width),[int]($visible.Top + .80*$visible.Height))
    }
    if ([TypeaheadNative]::GetForegroundWindow() -ne $Handle) { throw 'MTT is not in the foreground; keyboard input was not sent.' }
}

function Get-WindowBounds([IntPtr]$Handle) {
    $r=New-Object TypeaheadNative+Rect
    if (-not [TypeaheadNative]::GetWindowRect($Handle,[ref]$r)) { throw 'Missing window bounds' }
    return $r
}

function Assert-Foreground([IntPtr]$Handle) {
    if ([TypeaheadNative]::GetForegroundWindow() -ne $Handle) { throw 'Target lost keyboard focus.' }
}
function Key-Down([byte]$vk) { $flag=if($vk -in @(0x23,0x25,0x27)){1}else{0}; [TypeaheadNative]::keybd_event($vk,[byte]([TypeaheadNative]::MapVirtualKey($vk,0) -band 0xff),$flag,[UIntPtr]::Zero) }
function Key-Up([byte]$vk) { $flag=if($vk -in @(0x23,0x25,0x27)){3}else{2}; [TypeaheadNative]::keybd_event($vk,[byte]([TypeaheadNative]::MapVirtualKey($vk,0) -band 0xff),$flag,[UIntPtr]::Zero) }
function Send-Key([byte]$vk) {
    Assert-Foreground $hwnd
    Key-Down $vk
    try { Start-Sleep -Milliseconds 80 } finally { Key-Up $vk }
    Start-Sleep -Milliseconds 130
}
function Send-Ctrl([byte]$vk) {
    Assert-Foreground $hwnd
    Key-Down 0x11
    try { Start-Sleep -Milliseconds 150; Send-Key $vk; Start-Sleep -Milliseconds 400 }
    finally { Key-Up 0x11 }
}
function Find-Visible([string]$Name) {
    $tree=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
    $el=Find-Element $tree $Name
    if ($el -and -not $el.Current.IsOffscreen -and -not $el.Current.BoundingRectangle.IsEmpty) { return $el }
}
function Save-Screen([string]$Name) {
    Assert-Foreground $hwnd
    $null=[TypeaheadNative]::DwmFlush()
    $r=Get-WindowBounds $hwnd
    $screen=[Windows.Forms.Screen]::FromHandle($hwnd).Bounds
    $bounds=[Drawing.Rectangle]::Intersect($screen,[Drawing.Rectangle]::FromLTRB($r.Left,$r.Top,$r.Right,$r.Bottom))
    $bmp=[Drawing.Bitmap]::new($bounds.Width,$bounds.Height)
    $g=[Drawing.Graphics]::FromImage($bmp)
    try {
        $g.CopyFromScreen($bounds.Left,$bounds.Top,0,0,$bounds.Size)
        $bmp.Save((Join-Path $out.FullName "$Name.png"),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $g.Dispose(); $bmp.Dispose() }
}
function Count-SelectionPixels($Element) {
    # Exact settled light-theme selection fill, not an arbitrary changed pixel or UIA inference.
    $b=$Element.Current.BoundingRectangle
    $r=Get-WindowBounds $hwnd
    $screen=[Windows.Forms.Screen]::FromHandle($hwnd).Bounds
    $rect=[Drawing.Rectangle]::Intersect($screen,[Drawing.Rectangle]::FromLTRB(
        [int][Math]::Ceiling($b.Left),[int][Math]::Ceiling($b.Top),[int][Math]::Floor($b.Right),[int][Math]::Floor($b.Bottom)))
    if ($rect.Top -lt $r.Top+95 -or $rect.Bottom -gt $r.Bottom-15 -or $rect.Left -lt $r.Left+150 -or $rect.Width -lt 10 -or $rect.Height -lt 10) { return 0 }
    $bmp=[Drawing.Bitmap]::new($rect.Width,$rect.Height)
    $g=[Drawing.Graphics]::FromImage($bmp)
    try {
        $g.CopyFromScreen($rect.Left,$rect.Top,0,0,$rect.Size)
        $matched=0
        for ($x=0;$x -lt $rect.Width;$x+=2) {
            for ($y=0;$y -lt $rect.Height;$y+=2) {
                $c=$bmp.GetPixel($x,$y)
                if ($c.R -eq 200 -and $c.G -eq 220 -and $c.B -eq 240) { $matched++ }
            }
        }
        return $matched
    } finally { $g.Dispose(); $bmp.Dispose() }
}
function Wait-Selected([string]$Name,[string]$Phase,[int]$Seconds=12) {
    $end=[DateTime]::UtcNow.AddSeconds($Seconds)
    do {
        Assert-Foreground $hwnd
        try { $el=Find-Visible $Name } catch { $el=$null }
        if ($el) {
            $pixels=Count-SelectionPixels $el
            if ($pixels -ge 100) {
                $proof.selections[$Phase]=[ordered]@{name=$Name; matchingLightPixelsSampled=$pixels; bounds=$el.Current.BoundingRectangle.ToString()}
                Save-Screen $Phase
                return
            }
        }
        Start-Sleep -Milliseconds 220
    } while ([DateTime]::UtcNow -lt $end)
    Save-Screen "failed-$Phase"
    throw "No visible selected row '$Name' during '$Phase'."
}
function Focused-Edit {
    $el=[Windows.Automation.AutomationElement]::FocusedElement
    if (-not $el -or $el.Current.ProcessId -ne $app.Id -or $el.Current.ControlType -ne [Windows.Automation.ControlType]::Edit) { throw 'Expected a real focused text editor in candidate.' }
    return $el
}
function Read-Editor {
    $null=Focused-Edit
    $p=$null
    $el=Focused-Edit
    if ($el.TryGetCurrentPattern([Windows.Automation.ValuePattern]::Pattern,[ref]$p)) { return $p.Current.Value }
    [Windows.Forms.Clipboard]::Clear()
    Send-Ctrl 0x41
    Send-Ctrl 0x43
    Start-Sleep -Milliseconds 500
    if ([Windows.Forms.Clipboard]::ContainsFileDropList()) {throw 'Clipboard came from file list, not focused editor.'}
    return [Windows.Forms.Clipboard]::GetText()
}
function Click-Verified($Element) {
    Assert-Foreground $hwnd
    $b=$Element.Current.BoundingRectangle
    $x=[int]($b.Left+$b.Width/2); $y=[int]($b.Top+$b.Height/2)
    if (-not [TypeaheadNative]::OwnPoint($hwnd,$x,$y)) {throw 'Click target outside verified foreground window.'}
    $null=[TypeaheadNative]::SetCursorPos($x,$y)
    [TypeaheadNative]::mouse_event(0x0002,0,0,0,[UIntPtr]::Zero)
    Start-Sleep -Milliseconds 90
    [TypeaheadNative]::mouse_event(0x0004,0,0,0,[UIntPtr]::Zero)
    Start-Sleep -Milliseconds 850
}

function Send-Alt([byte]$vk) {
    Assert-Foreground $hwnd
    Key-Down 0x12
    try { Start-Sleep -Milliseconds 50; Send-Key $vk }
    finally {Key-Up 0x12}
    Start-Sleep -Milliseconds 150
}
function Wait-Row([string]$Name,[int]$Milliseconds=18000) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        Assert-Foreground $hwnd
        try {$row=Find-Visible $Name} catch {$row=$null}
        if($row){return $row}
        Start-Sleep -Milliseconds 40
    }while($clock.ElapsedMilliseconds -lt $Milliseconds)
    throw "Actual visible row '$Name' not found."
}
function Wait-PaintedRow([string]$Name,[int]$Milliseconds=18000) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        Assert-Foreground $hwnd
        try {$row=Find-Visible $Name} catch {$row=$null}
        if($row){
            $b=$row.Current.BoundingRectangle
            $x=[int]($b.Left+24);$y=[int]($b.Top+3)
            $w=[Math]::Min(140,[int]$b.Width-24);$h=[int]$b.Height-6
            if($w -ge 30 -and $h -ge 6 -and [TypeaheadNative]::OwnPoint($hwnd,$x,$y)){
                $bmp=[Drawing.Bitmap]::new($w,$h);$g=[Drawing.Graphics]::FromImage($bmp)
                try {
                    $null=[TypeaheadNative]::DwmFlush()
                    $g.CopyFromScreen($x,$y,0,0,$bmp.Size)
                    $glyphs=0
                    for($py=0;$py -lt $h;$py++){for($px=0;$px -lt $w;$px++){
                        $c=$bmp.GetPixel($px,$py);if([Math]::Max([Math]::Max($c.R,$c.G),$c.B) -lt 165){$glyphs++}
                    }}
                    if($glyphs -ge 20){return $row}
                } finally {$g.Dispose();$bmp.Dispose()}
            }
        }
        Start-Sleep -Milliseconds 80
    }while($clock.ElapsedMilliseconds -lt $Milliseconds)
    throw "Actual painted row '$Name' not found."
}
function Assert-Folder([string]$Expected,[string]$Phase) {
    $marker=switch($Expected){'A'{'Anchor.txt'}'Branch'{'ChildOnly.txt'}'B'{'SiblingOnly.txt'}default{throw 'Unexpected fixture folder.'}}
    $null=Wait-PaintedRow $marker
    foreach($otherMarker in @('Anchor.txt','ChildOnly.txt','SiblingOnly.txt') | Where-Object {$_ -ne $marker}){
        if(Find-Visible $otherMarker){throw "Stale or wrong folder marker $otherMarker in $Phase"}
    }
    $proof.steps[$Phase]=[ordered]@{Folder=$Expected;VisibleMarker=$marker}
    Save-Screen $Phase
}
function Assert-SelectedPath([string]$Path) {
    [Windows.Forms.Clipboard]::Clear()
    Send-Ctrl 0x43
    $deadline=[DateTime]::UtcNow.AddSeconds(5)
    do {
        $paths=@([Windows.Forms.Clipboard]::GetFileDropList())
        if($paths.Count -eq 1 -and $paths[0] -ceq $Path){return}
        Start-Sleep -Milliseconds 100
    }while([DateTime]::UtcNow -lt $deadline)
    throw "Actual CF_HDROP selection did not match '$Path'."
}
function Set-Address([string]$Path) {
    Send-Ctrl 0x4C
    $null=Focused-Edit
    Send-Ctrl 0x41
    [Windows.Forms.Clipboard]::SetText($Path)
    Send-Ctrl 0x56
    if((Read-Editor) -cne $Path){throw 'Actual address editor did not receive destination.'}
    Send-Key 0x0D
}
function Assert-Address([string]$Path) {
    Send-Ctrl 0x4C
    $actual=Read-Editor
    if($actual.TrimEnd([char]92) -ine $Path.TrimEnd([char]92)){throw "Actual location '$actual' was expected '$Path'."}
    Send-Key 0x1B
}
function Click-BlankFileView {
    # The fresh fixture contains at most three short file rows; lower-right
    # file view is empty. Avoid slowly clicking the already selected filename,
    # which legitimately triggers inline rename.
    Assert-Foreground $hwnd
    $r=Get-WindowBounds $hwnd
    $wa=[Windows.Forms.Screen]::FromHandle($hwnd).WorkingArea
    $b=[Drawing.Rectangle]::Intersect($wa,[Drawing.Rectangle]::FromLTRB($r.Left,$r.Top,$r.Right,$r.Bottom))
    $x=[int]($b.Left+0.75*$b.Width);$y=[int]($b.Top+0.70*$b.Height)
    if(-not [TypeaheadNative]::OwnPoint($hwnd,$x,$y)){throw 'Blank file-view point not on verified app.'}
    $null=[TypeaheadNative]::SetCursorPos($x,$y)
    [TypeaheadNative]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
    Start-Sleep -Milliseconds 60
    [TypeaheadNative]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
    Start-Sleep -Milliseconds 180
    Assert-Foreground $hwnd
}
function Click-ToolbarBack {
    # Config is explicit: 96 DPI, visible command bar, tab strip 36 DIP, nav
    # padding left 8/top 7, first 30x30 navigation button is Back. Native client
    # coordinates exclude maximize/invisible nonclient margins.
    Assert-Foreground $hwnd
    $p=[TypeaheadNative]::ClientPoint($hwnd,23,58)
    if(-not [TypeaheadNative]::OwnPoint($hwnd,$p.X,$p.Y)){throw 'Back toolbar point not on the verified app.'}
    $null=[TypeaheadNative]::SetCursorPos($p.X,$p.Y)
    Start-Sleep -Milliseconds 1000
    Save-Screen 'toolbar-back-hover-before-click'
    if(-not [TypeaheadNative]::OwnPoint($hwnd,$p.X,$p.Y)){throw 'Back toolbar no longer safely clickable.'}
    [TypeaheadNative]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
    Start-Sleep -Milliseconds 60
    [TypeaheadNative]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
    Start-Sleep -Milliseconds 160
}
function Find-SearchEditor {
    $root=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
    $rb=Get-WindowBounds $hwnd
    $cond=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::Edit)
    $search=@($root.FindAll([Windows.Automation.TreeScope]::Descendants,$cond) | Where-Object {
        $b=$_.Current.BoundingRectangle
        -not $_.Current.IsOffscreen -and -not $b.IsEmpty -and $b.Top -lt ($rb.Top+130) -and $b.Left -gt ($rb.Left+($rb.Right-$rb.Left)*0.55)
    } | Sort-Object {$_.Current.BoundingRectangle.Left} -Descending)
    if($search.Count -lt 1){throw 'No actual visible local search editor.'}
    return $search[0]
}
$app=$null
try {
    $app=Start-Process -FilePath $exe -ArgumentList @('--open-folder',('"{0}"' -f $folderA.FullName)) -WorkingDirectory (Split-Path $exe) -PassThru
    $hwnd=[IntPtr]::Zero
    for($attempt=0;$attempt -lt 45;$attempt++){
        $app.Refresh();if($app.HasExited){throw "Candidate exited: $($app.ExitCode)"}
        $hwnd=[TypeaheadNative]::FindVisibleMainWindow([uint32]$app.Id)
        if($hwnd -ne [IntPtr]::Zero){break}
        Start-Sleep -Seconds 1
    }
    if($hwnd -eq [IntPtr]::Zero){throw 'No actual visible candidate window.'}
    $null=[TypeaheadNative]::ShowWindowAsync($hwnd,3)
    Ensure-Foreground $hwnd $app.Id
    $proof.dpi=[TypeaheadNative]::GetDpiForWindow($hwnd)
    if($proof.dpi -ne 96){throw 'Expected 96 DPI for source-calibrated toolbar click and visible row check.'}
    # Fixed startup with Remember Workspace OFF creates an initial history at A.
    Click-Verified (Wait-Row 'Anchor.txt')
    Send-Key 0x08
    Assert-Folder 'A' '01-no-history-backspace'
    Assert-Address $folderA.FullName
    Click-BlankFileView
    if([TypeaheadNative]::Language($hwnd) -ne 0x0409){
        $null=[TypeaheadNative]::RequestLanguage($hwnd,'00000409');Start-Sleep -Milliseconds 900
        if([TypeaheadNative]::Language($hwnd) -ne 0x0409){throw 'Expected English keyboard for physical filename prefix.'}
    }
    # Select Branch by the real letter key, then enter and return before the
    # old typeahead prefix would expire. Require visible child marker first.
    $prefixClock=[Diagnostics.Stopwatch]::StartNew()
    Send-Key 0x42
    $selected=Wait-Row 'Branch' 400
    if((Count-SelectionPixels $selected) -lt 100){throw 'Actual B-prefix did not visibly select Branch.'}
    Send-Key 0x0D
    $null=Wait-Row 'ChildOnly.txt' 850
    $beforeKey=$prefixClock.ElapsedMilliseconds
    if($beforeKey -ge 1450){throw "Immediate-after-typeahead proof exceeded 1450ms: $beforeKey"}
    Send-Key 0x08
    Assert-Folder 'A' '02-immediate-after-enter'
    $proof.steps['02-immediate-after-enter']['PrefixToBackspaceMs']=$beforeKey
    # Build A -> Branch -> B; B is NOT a child of Branch. This distinguishes
    # history Back from go-up-to-parent even if both routes show real folders.
    Click-Verified (Wait-Row 'Branch');Send-Key 0x0D
    Assert-Folder 'Branch' '03-enter-branch'
    Set-Address $folderB.FullName
    Assert-Folder 'B' '04-unrelated-address'
    Click-Verified (Wait-Row 'SiblingOnly.txt')
    Assert-SelectedPath (Join-Path $folderB.FullName 'SiblingOnly.txt')
    Send-Key 0x08
    Assert-Folder 'Branch' '05-selected-file-backspace-history'
    Assert-Address $branch.FullName
    Click-BlankFileView
    Send-Alt 0x27
    Assert-Folder 'B' '06-alt-right-forward'
    Send-Alt 0x25
    Assert-Folder 'Branch' '07-alt-left-back'
    Send-Alt 0x27
    Assert-Folder 'B' '08-alt-right-again'
    Click-ToolbarBack
    Assert-Folder 'Branch' '09-real-toolbar-back-same-history'
    Send-Alt 0x27
    Assert-Folder 'B' '10-alt-right-after-toolbar'
    Click-BlankFileView
    # Issue multiple real key-downs with no intervening key-up. Egui/Winit
    # see the held physical key, so only the first press can navigate.
    Assert-Foreground $hwnd
    Key-Down 0x08
    try {
        $null=Wait-PaintedRow 'ChildOnly.txt'
        if(([TypeaheadNative]::GetAsyncKeyState(0x08) -band 0x8000) -eq 0){throw 'Backspace was not held during repeat proof.'}
        for($i=0;$i -lt 8;$i++){Assert-Foreground $hwnd;Key-Down 0x08;Start-Sleep -Milliseconds 100}
    }finally{Key-Up 0x08}
    Assert-Folder 'Branch' '10b-held-repeat-one-step'
    $proof.steps['10b-held-repeat-one-step']['RepeatedDownsWithoutRelease']=8
    Send-Key 0x08
    Assert-Folder 'A' '10c-next-independent-press'
    Send-Key 0x08
    Assert-Folder 'A' '10d-no-history-again'
    Assert-Address $folderA.FullName
    Click-BlankFileView
    Send-Alt 0x27
    Assert-Folder 'Branch' '10e-forward-after-repeat'
    Send-Alt 0x27
    Assert-Folder 'B' '10f-forward-to-search-fixture'
    Assert-Address $folderB.FullName
    # Current, unexpired filename-prefix editing still consumes Backspace.
    Click-Verified (Wait-Row 'SiblingOnly.txt');Start-Sleep -Milliseconds 1600
    Send-Key 0x41;Send-Key 0x42;Send-Key 0x43
    $prefixClock=[Diagnostics.Stopwatch]::StartNew()
    $abc=Wait-Row 'abc-target.txt' 400
    if((Count-SelectionPixels $abc) -lt 100){throw 'Actual abc filename prefix did not visibly select abc-target.'}
    if($prefixClock.ElapsedMilliseconds -gt 1100){throw 'Prefix proof expired before actual Backspace.'}
    Send-Key 0x08
    Wait-Selected 'ab0-prefix.txt' '11-active-prefix-backspace'
    Assert-SelectedPath (Join-Path $folderB.FullName 'ab0-prefix.txt')
    Assert-Folder 'B' '12-active-prefix-stays-folder'
    # Address editing deletes its last character; never commit the changed path.
    Send-Ctrl 0x4C
    $address=Read-Editor
    if($address.TrimEnd([char]92) -ine $folderB.FullName){throw 'Unexpected actual initial address.'}
    Send-Key 0x23;Send-Key 0x08
    $edited=Read-Editor
    if($edited -cne $address.Substring(0,$address.Length-1)){throw "Backspace did not edit actual address: '$edited'."}
    Save-Screen '13-address-backspace-edit'
    $proof.steps['13-address-backspace-edit']=[ordered]@{Original=$address;Edited=$edited}
    Send-Key 0x1B
    Assert-Folder 'B' '14-address-cancel-same-folder'
    # Text-mode search stays a field; a genuine filtered file confirms content.
    Click-Verified (Find-SearchEditor)
    Send-Key 0x41;Send-Key 0x42;Send-Key 0x43
    if((Read-Editor) -cne 'abc'){throw 'Actual local search did not contain abc.'}
    Send-Key 0x23;Send-Key 0x08
    if((Read-Editor) -cne 'ab'){throw 'Backspace did not edit local search to ab.'}
    $hit=Wait-PaintedRow 'ab0-prefix.txt'
    Click-Verified $hit
    Wait-Selected 'ab0-prefix.txt' '15-search-backspace-edit'
    Assert-SelectedPath (Join-Path $folderB.FullName 'ab0-prefix.txt')
    $proof.steps['15-search-backspace-edit']='abc -> ab, real selected and copied search hit'
    # Clearing the actual search is a navigation back to its containing B.
    # It leaves this valid search view in history. Do not rely on Escape or
    # assume that the previous location must be a filesystem folder.
    Click-Verified (Wait-Row 'Clear search')
    Assert-Folder 'B' '16-search-clear-same-folder'
    Assert-Address $folderB.FullName
    Click-BlankFileView
    Send-Key 0x08
    $hit=Wait-PaintedRow 'ab0-prefix.txt'
    Click-Verified $hit
    Wait-Selected 'ab0-prefix.txt' '16b-backspace-restores-search-view'
    if(Find-Visible 'SiblingOnly.txt'){throw 'Search history restored unfiltered filesystem folder.'}
    Assert-SelectedPath (Join-Path $folderB.FullName 'ab0-prefix.txt')
    Click-Verified (Find-SearchEditor)
    if((Read-Editor) -cne 'ab'){throw 'Previous search history did not restore the exact real query.'}
    $proof.steps['16b-backspace-restores-search-view']='previous Search results in B, exact ab query, copied real hit'
    Click-BlankFileView
    Send-Alt 0x27
    Assert-Folder 'B' '16c-forward-restores-folder'
    Assert-Address $folderB.FullName
    # Inline rename editing: cancel, do not rename any fixture file.
    Click-Verified (Wait-Row 'SiblingOnly.txt');Send-Key 0x71
    $rename=Read-Editor
    if($rename -cne 'SiblingOnly.txt'){throw "Actual F2 editor mismatch: '$rename'"}
    Send-Key 0x23;Send-Key 0x08
    $renamedText=Read-Editor
    if($renamedText -cne $rename.Substring(0,$rename.Length-1)){throw 'Backspace did not edit inline rename text.'}
    Save-Screen '17-rename-backspace-edit'
    $proof.steps['17-rename-backspace-edit']=[ordered]@{Original=$rename;Edited=$renamedText}
    Send-Key 0x1B
    Assert-Folder 'B' '18-rename-cancel-same-folder'
    Assert-Address $folderB.FullName
    $afterFiles=@(Get-ChildItem -LiteralPath $fixture.FullName -Recurse -File | Sort-Object FullName | ForEach-Object { $_.FullName+'|'+(Get-FileHash -LiteralPath $_.FullName).Hash })
    if(@(Compare-Object $beforeFiles $afterFiles).Count){throw 'Synthetic file names or contents changed.'}
    $proof.steps['fileDataUnchanged']=$true
}catch{
    $proof.error=$_.Exception.Message
    try {if($hwnd -and [TypeaheadNative]::GetForegroundWindow() -eq $hwnd){Save-Screen 'failed'}}catch{}
    throw
}finally{
    $proof | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $out.FullName 'backspace-navigation.json') -Encoding UTF8
    if($app -and -not $app.HasExited){Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue}
}
