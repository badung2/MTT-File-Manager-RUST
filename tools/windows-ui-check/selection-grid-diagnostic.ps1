param([Parameter(Mandatory=$true)][string]$Candidate,[ValidateSet('light','dark')][string]$Theme,[ValidateSet('list','grid','column_list','miller')][string]$ViewMode='list',[ValidateSet('fast1','fast2','settled')][string]$DiagnosticMode='fast1')
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true') {
    throw 'Run this synthetic desktop test on a disposable GitHub Actions runner.'
}
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing, System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
public static class LocalSearchCapture {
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
            if (pid != target || !IsWindowVisible(hwnd) || Cloaked(hwnd) || !Title(hwnd).Contains("MTT File Manager"))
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
    [DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, int data, UIntPtr extra);
}
'@
$null = [LocalSearchCapture]::SetThreadDpiAwarenessContext([IntPtr](-4))
$os = Get-CimInstance Win32_OperatingSystem
if ($os.Caption -notlike '*Windows*') { throw 'Capture must use a Windows desktop runner.' }
Write-Host "$($os.Caption) build $($os.BuildNumber)"



$fixtureParent = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'MTT-Click-Parent') -Force
$fixture = New-Item -ItemType Directory -Path (Join-Path $fixtureParent.FullName 'MTT-Click-Fixture') -Force
[IO.File]::WriteAllText((Join-Path $fixtureParent.FullName 'Ancestor.txt'),'Synthetic ancestor')
foreach ($n in @('Alpha','Bravo','Charlie')) { [IO.File]::WriteAllText((Join-Path $fixture.FullName "$n.txt"),"Synthetic $n") }
$rootApp = @(Get-ChildItem -LiteralPath $Candidate -Recurse -Filter 'mtt-file-manager.exe' -File)
if ($rootApp.Count -ne 1) { throw 'Expected exactly one built MTT app.' }
$exe=$rootApp[0].FullName
Write-Host ("App SHA256: " + (Get-FileHash -LiteralPath $exe).Hash)
$state=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager\state\app_state.db'
if (Test-Path $state) { throw 'Expected a clean runner profile.' }
$env:MTT_FIXTURE_STATE=$state
$env:MTT_TEST_THEME=$Theme
$env:MTT_TEST_VIEW=$ViewMode
Write-Host "Diagnostic mode: $DiagnosticMode"
@'
import json,os,sqlite3
from pathlib import Path
p=Path(os.environ["MTT_FIXTURE_STATE"])
p.parent.mkdir(parents=True,exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute("CREATE TABLE user_preferences (key TEXT PRIMARY KEY,value TEXT)")
    db.executemany("INSERT INTO user_preferences VALUES (?,?)", [
        ("language","ko-KR"),("theme_mode",os.environ["MTT_TEST_THEME"]),("view_mode",os.environ["MTT_TEST_VIEW"]),
        ("interface_scale","1"),("list_stripes_enabled","false"),("show_preview_panel","true"),
        ("hover_preview","true"),("dual_panel_enabled","false"),("minimize_to_tray","false"),
        ("window_is_maximized","false"),("window_width","1100"),("window_height","700"),
    ])
    def cols(names):
        return {"columns":[{"id":name,"visible":True,"width":300.0 if name=="Name" else 160.0} for name in names]}
    layout={"files":cols(["Name","Date","Type","Size"]),"computer":cols(["Name","TotalSpace","FreeSpace"]),"recycle_bin":cols(["Name","Date","Type","Size"])}
    db.execute("INSERT INTO user_preferences VALUES ('list_columns',?)",(json.dumps(layout),))
'@ | python -
if ($LASTEXITCODE) { throw 'Failed to seed fixture profile.' }
$out=New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE "selection-proof-$Theme-$ViewMode") -Force
$ws=New-Object -ComObject WScript.Shell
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
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) {
        if (-not [LocalSearchCapture]::PostAppClick($Handle,$px,$py)) { throw 'Could not click verified app control.' }
    } else {
        $null = [LocalSearchCapture]::SetCursorPos($px,$py)
        [LocalSearchCapture]::mouse_event(0x0002,0,0,0,[UIntPtr]::Zero)
        [LocalSearchCapture]::mouse_event(0x0004,0,0,0,[UIntPtr]::Zero)
    }
}


function Wait-Visible {
    param([IntPtr]$Handle,[string]$Label,[int]$Seconds=20)
    $until = [DateTime]::UtcNow.AddSeconds($Seconds)
    do {
        $root = [Windows.Automation.AutomationElement]::FromHandle($Handle)
        $element = Find-Element $root $Label
        if ($element -and -not $element.Current.IsOffscreen) { return $element }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::UtcNow -lt $until)
    throw "Expected visible UI element '$Label'."
}
function Ensure-Foreground([IntPtr]$Handle,[int]$ProcessId) {
    for ($i=0;$i -lt 5;$i++) {
        if ([LocalSearchCapture]::GetForegroundWindow() -eq $Handle) { return }
        $old = [LocalSearchCapture]::GetForegroundWindow()
        if ([LocalSearchCapture]::Title($old) -eq 'Microsoft account') {
            $null = [LocalSearchCapture]::ShowWindowAsync($old,6)
        }
        $null = $ws.AppActivate($ProcessId)
        $null = [LocalSearchCapture]::SetForegroundWindow($Handle)
        Start-Sleep -Milliseconds 400
    }
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) {
        $target = New-Object LocalSearchCapture+Rect
        if (-not [LocalSearchCapture]::GetWindowRect($Handle,[ref]$target)) { throw 'Missing MTT bounds' }
        $screen = [Windows.Forms.Screen]::FromHandle($Handle).WorkingArea
        $visible = [Drawing.Rectangle]::Intersect($screen,[Drawing.Rectangle]::FromLTRB($target.Left,$target.Top,$target.Right,$target.Bottom))
        $null = [LocalSearchCapture]::ForegroundByClick($Handle,[int]($visible.Left + .65*$visible.Width),[int]($visible.Top + .80*$visible.Height))
    }
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) { throw 'MTT is not in the foreground; keyboard input was not sent.' }
}

function Get-WindowBounds([IntPtr]$Handle) {
    $r=New-Object LocalSearchCapture+Rect
    if (-not [LocalSearchCapture]::GetWindowRect($Handle,[ref]$r)) { throw 'Missing window bounds' }
    return $r
}
function Move-Real([IntPtr]$Handle,[int]$x,[int]$y) {
    $r=Get-WindowBounds $Handle
    $screenX=$r.Left+$x; $screenY=$r.Top+$y
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle -or -not [LocalSearchCapture]::OwnPoint($Handle,$screenX,$screenY)) { throw "Refuse pointer outside verified target at $x,$y" }
    $null=[LocalSearchCapture]::SetCursorPos($screenX,$screenY)
}
function Click-Real([IntPtr]$Handle,[int]$x,[int]$y,[ValidateSet('Ctrl','Shift','None')][string]$Modifier='None') {
    Move-Real $Handle $x $y
    Start-Sleep -Milliseconds 150
    $vk = if ($Modifier -eq 'Ctrl') { 0x11 } elseif ($Modifier -eq 'Shift') { 0x10 } else { 0 }
    if ($vk) {
        [LocalSearchCapture]::keybd_event([byte]$vk,0,0,[UIntPtr]::Zero)
        Start-Sleep -Milliseconds 450
    }
    try {
        if ($vk -and [LocalSearchCapture]::GetAsyncKeyState($vk) -ge 0) { throw "Modifier $Modifier not held before the click." }
        [LocalSearchCapture]::mouse_event(0x0002,0,0,0,[UIntPtr]::Zero)
        Start-Sleep -Milliseconds 110
        [LocalSearchCapture]::mouse_event(0x0004,0,0,0,[UIntPtr]::Zero)
        if (-not $vk -and $DiagnosticMode -eq 'settled') {
            # Physical cursor remains on the released click target until the next frames.
            Start-Sleep -Milliseconds 300
        }
        if ($vk) {
            # Winit can sample modifier state during a later frame. Keep the key
            # down until both pointer events have been processed by the actual app.
            Start-Sleep -Milliseconds 500
            if ([LocalSearchCapture]::GetAsyncKeyState($vk) -ge 0) { throw "Modifier $Modifier unexpectedly released." }
        }
    } finally { if ($vk) { [LocalSearchCapture]::keybd_event([byte]$vk,0,2,[UIntPtr]::Zero) } }
}
function Take-Shot([IntPtr]$Handle,[string]$Name,[int]$DelayMs=1250) {
    Start-Sleep -Milliseconds $DelayMs
    $null=[LocalSearchCapture]::DwmFlush()
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) { throw 'MTT not foreground at capture' }
    $r=Get-WindowBounds $Handle
    $w=$r.Right-$r.Left; $h=$r.Bottom-$r.Top
    $screen=[Windows.Forms.Screen]::FromHandle($Handle).Bounds
    $visible=[Drawing.Rectangle]::Intersect($screen,[Drawing.Rectangle]::FromLTRB($r.Left,$r.Top,$r.Right,$r.Bottom))
    $bit=[Drawing.Bitmap]::new($w,$h)
    $g=[Drawing.Graphics]::FromImage($bit)
    try {
        $g.CopyFromScreen($visible.Left,$visible.Top,$visible.Left-$r.Left,$visible.Top-$r.Top,$visible.Size)
        $bit.Save((Join-Path $out.FullName "$Name.png"),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $g.Dispose(); $bit.Dispose() }
    Write-Host "Captured $Theme/$Name ${w}x${h}"
}
function Report-UIA([IntPtr]$Handle,[string]$Phase) {
    $root=[Windows.Automation.AutomationElement]::FromHandle($Handle)
    $rows=0
    $found=@()
    foreach ($el in $root.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition)) {
        if ($el.Current.IsOffscreen) { continue }
        $n=$el.Current.Name
        if ($n -match '(Alpha|Bravo|Charlie|Ancestor|선택|항목)') {
            $p=$null
            $supports=$el.TryGetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern,[ref]$p)
            if ($supports) { $rows++; $selected=$p.Current.IsSelected } else { $selected='not exposed' }
            $b=$el.Current.BoundingRectangle
            $found+=("$n | selectionItem=$selected | bounds=$b")
        }
    }
    Write-Host "UIA $Phase selection-item patterns=$rows"
    $found | Set-Content -Encoding UTF8 (Join-Path $out.FullName "$Phase-uia.txt")
    $found | ForEach-Object { Write-Host "  $_" }
}
function Read-FileClipboard {
    @([Windows.Forms.Clipboard]::GetFileDropList() | ForEach-Object { [IO.Path]::GetFileName($_) } | Sort-Object)
}
function Assert-CopySelection([IntPtr]$Handle,[string[]]$Names,[string]$Phase='selection') {
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) { throw 'MTT lost focus.' }
    $ctrl=[LocalSearchCapture]::GetAsyncKeyState(0x11)
    $shift=[LocalSearchCapture]::GetAsyncKeyState(0x10)
    $left=[LocalSearchCapture]::GetAsyncKeyState(0x01)
    Write-Host "Copy $Phase modifier state Ctrl=$ctrl Shift=$shift LButton=$left"
    if ($ctrl -lt 0 -or $shift -lt 0 -or $left -lt 0) { throw 'Unexpected held input before copy.' }
    [Windows.Forms.Clipboard]::Clear()
    $seq=[LocalSearchCapture]::GetClipboardSequenceNumber()
    [Windows.Forms.SendKeys]::SendWait('^c')
    $end=[DateTime]::UtcNow.AddSeconds(8)
    do {
        Start-Sleep -Milliseconds 300
        $actual=@(Read-FileClipboard)
        if (($actual -join ',') -ceq (($Names | Sort-Object) -join ',')) {
            Write-Host "Selected actual CF_HDROP paths: $($actual -join ','); clipboard seq=$seq->$([LocalSearchCapture]::GetClipboardSequenceNumber())"
            return
        }
    } while ([DateTime]::UtcNow -lt $end)
    Write-Host "First copy failed in ${Phase}: expected $($Names -join ','); actual $($actual -join ','); clipboard seq=$seq->$([LocalSearchCapture]::GetClipboardSequenceNumber())"
    Take-Shot $Handle "diagnostic-$Phase-copy-failed"
    Report-UIA $Handle "diagnostic-$Phase-copy-failed"
    if ($Phase -eq 'reset-Alpha') {
        # Only retry the copy shortcut if the inspector proves Alpha is
        # already selected. Never retry the click and hide a selection failure.
        $inspector=Wait-Visible $Handle 'Synthetic Alpha' 2
        if (-not $inspector) { throw 'Alpha inspector not observed, selection input failed.' }
        Write-Host 'Alpha selection visible; test an ordinary held Ctrl+C rather than another click.'
        [Windows.Forms.Clipboard]::Clear()
        $retrySeq=[LocalSearchCapture]::GetClipboardSequenceNumber()
        [LocalSearchCapture]::keybd_event(0x11,0,0,[UIntPtr]::Zero)
        try {
            Start-Sleep -Milliseconds 250
            [LocalSearchCapture]::keybd_event(0x43,0,0,[UIntPtr]::Zero)
            Start-Sleep -Milliseconds 120
            [LocalSearchCapture]::keybd_event(0x43,0,2,[UIntPtr]::Zero)
            Start-Sleep -Milliseconds 250
        } finally { [LocalSearchCapture]::keybd_event(0x11,0,2,[UIntPtr]::Zero) }
        $end=[DateTime]::UtcNow.AddSeconds(8)
        do {
            Start-Sleep -Milliseconds 300
            $actual=@(Read-FileClipboard)
            if (($actual -join ',') -ceq (($Names | Sort-Object) -join ',')) {
                Write-Host "HELD-COPY RETRY VERIFIED: $($actual -join ','); clipboard seq=$retrySeq->$([LocalSearchCapture]::GetClipboardSequenceNumber())"
                return
            }
        } while ([DateTime]::UtcNow -lt $end)
    }
    throw "Expected native clipboard paths $($Names -join ','), got $($actual -join ',')."
}
$app=Start-Process -FilePath $exe -ArgumentList @('--open-folder',('"{0}"' -f $fixture.FullName)) -WorkingDirectory (Split-Path $exe) -PassThru
try {
    $hwnd=[IntPtr]::Zero
    for ($attempt=0;$attempt -lt 45;$attempt++) {
        $app.Refresh()
        if ($app.HasExited) { throw "Application exited: $($app.ExitCode)" }
        $hwnd=[LocalSearchCapture]::FindVisibleMainWindow([uint32]$app.Id)
        if ($hwnd -ne [IntPtr]::Zero) { break }
        Start-Sleep -Seconds 1
    }
    if ($hwnd -eq [IntPtr]::Zero) { throw 'No visible MTT window' }
    $null=[LocalSearchCapture]::ShowWindowAsync($hwnd,3)
    Ensure-Foreground $hwnd $app.Id
    $null=Wait-Visible $hwnd '3개 항목'
    $r=Get-WindowBounds $hwnd
    $dpi=[LocalSearchCapture]::GetDpiForWindow($hwnd)
    Write-Host "Bounds=$($r.Left),$($r.Top),$($r.Right),$($r.Bottom); DPI=$dpi"
    if ($dpi -ne 96 -or ($r.Right-$r.Left) -lt 950 -or ($r.Bottom-$r.Top) -lt 650) { throw 'Unexpected desktop geometry; do not click unverified coordinates.' }

    # Coordinates use the same 96 DPI desktop and fixture layout already
    # verified by the delivered build. Grid names are actual UIA labels.
    $emptyX=400; $emptyY=440
    $down='{DOWN}'
    if ($ViewMode -eq 'grid') {
        $down='{RIGHT}'
        $points=@()
        foreach ($name in @('Alpha.txt','Bravo.txt','Charlie.txt')) {
            $el=Wait-Visible $hwnd $name
            $b=$el.Current.BoundingRectangle
            if ($b.IsEmpty -or $b.Left -lt ($r.Left+207) -or $b.Right -gt ($r.Left+733)) { throw "Grid filename '$name' isn't in the expected file viewport." }
            $points+=,[int[]]@([int]($b.Left+$b.Width/2-$r.Left),[int]($b.Top+$b.Height/2-$r.Top))
            Write-Host "Grid $name bounds=$b"
        }
    } elseif ($ViewMode -eq 'column_list') {
        $points=@([int[]]@(270,146),[int[]]@(270,170),[int[]]@(270,194))
    } elseif ($ViewMode -eq 'miller') {
        # Actual baseline capture: the focused pane begins at x=529, with
        # a partly clipped 280px column and 24px name-only rows.
        $points=@([int[]]@(585,148),[int[]]@(585,172),[int[]]@(585,196))
        $emptyX=650
    } else {
        $points=@([int[]]@(270,182),[int[]]@(270,206),[int[]]@(270,230))
    }
    function Click-Item([int]$index,[string]$Modifier='None') {
        Click-Real $hwnd $points[$index][0] $points[$index][1] -Modifier $Modifier
    }
    Click-Real $hwnd $emptyX $emptyY
    Move-Real $hwnd $emptyX $emptyY
    Take-Shot $hwnd '00-unselected'
    Report-UIA $hwnd '00-unselected'
    Move-Real $hwnd $points[0][0] $points[0][1]
    Take-Shot $hwnd '01-hover'
    Click-Item 0
    Move-Real $hwnd $emptyX $emptyY
    Take-Shot $hwnd '02-single-click'
    Report-UIA $hwnd '02-single-click'
    Assert-CopySelection $hwnd @('Alpha.txt')
    [Windows.Forms.SendKeys]::SendWait($down)
    Move-Real $hwnd $emptyX $emptyY
    Take-Shot $hwnd '03-keyboard'
    Report-UIA $hwnd '03-keyboard'
    Assert-CopySelection $hwnd @('Bravo.txt')
    Click-Item 2 'Ctrl'
    Move-Real $hwnd $emptyX $emptyY
    Take-Shot $hwnd '04-ctrl-click'
    Report-UIA $hwnd '04-ctrl-click'
    Assert-CopySelection $hwnd @('Bravo.txt','Charlie.txt')
    Click-Item 0
    Move-Real $hwnd $emptyX $emptyY
    Take-Shot $hwnd '04b-reset-alpha' 650
    Report-UIA $hwnd '04b-reset-alpha'
    $null=Wait-Visible $hwnd 'Synthetic Alpha' 3
    Assert-CopySelection $hwnd @('Alpha.txt') 'reset-Alpha'
    Click-Item 2 'Shift'
    Move-Real $hwnd $emptyX $emptyY
    Take-Shot $hwnd '05-shift-range'
    Report-UIA $hwnd '05-shift-range'
    Assert-CopySelection $hwnd @('Alpha.txt','Bravo.txt','Charlie.txt')
    Click-Real $hwnd $emptyX $emptyY
    Move-Real $hwnd $emptyX ($emptyY+10)
    Take-Shot $hwnd '06-deselected'
    Report-UIA $hwnd '06-deselected'
    if ($ViewMode -eq 'miller') {
        # Parent pane contains only the synthetic folder and Ancestor.txt.
        Click-Real $hwnd 390 172
        Move-Real $hwnd $emptyX $emptyY
        Take-Shot $hwnd '07-ancestor-selection'
        Report-UIA $hwnd '07-ancestor-selection'
        Assert-CopySelection $hwnd @('Ancestor.txt')
    }
    @'
import os
from pathlib import Path
from PIL import Image
theme=os.environ["MTT_TEST_THEME"]
view=os.environ["MTT_TEST_VIEW"]
p=Path(os.environ["GITHUB_WORKSPACE"])/("selection-proof-"+theme+"-"+view)
selection=(200,220,240) if theme=="light" else (40,60,90)
hover=(229,243,255) if theme=="light" else (50,60,70)
# Only count central file pane pixels, not sidebar and details inspector.
region=(208,135,733,690)
def pixels(name, rgb):
    img=Image.open(p/(name+".png")).convert("RGB").crop(region)
    return sum(v == rgb for v in img.getdata())
baseline=pixels("00-unselected",selection)
hover_initial=pixels("00-unselected",hover)
hover_pixels=pixels("01-hover",hover)-hover_initial
single=pixels("02-single-click",selection)-baseline
keyboard=pixels("03-keyboard",selection)-baseline
ctrl=pixels("04-ctrl-click",selection)-baseline
shift=pixels("05-shift-range",selection)-baseline
deselected=pixels("06-deselected",selection)-baseline
print(f"{theme}/{view}: hover {hover_pixels}, selected fill single={single}, keyboard={keyboard}, ctrl={ctrl}, shift={shift}, deselected={deselected}; exact RGB={selection}")
# Pixel interior must be filled, and remain filled after cursor moves away.
# A 2px outline could not satisfy this across all modes in this fixture.
assert hover_pixels > 300, "Missing distinct hover fill"
assert single > 3000 and keyboard > 3000, "No visible filled selection"
assert ctrl > single * 1.6 and shift > single * 2.3, "Selection fill count did not grow with multiselect"
assert deselected <= 150, "Selection fill remained after deselect"
if view=="miller":
    ancestor=pixels("07-ancestor-selection",selection)-baseline
    print(f"Miller ancestor selection fill={ancestor}")
    assert ancestor > 3000, "Ancestor selection has no filled row"
'@ | python -
    if ($LASTEXITCODE) { throw 'Pixel comparison failed' }
} finally {
    if (-not $app.HasExited) { $null=$app.CloseMainWindow(); if (-not $app.WaitForExit(5000)) { Stop-Process -Id $app.Id -Force } }
}
