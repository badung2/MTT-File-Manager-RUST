param([Parameter(Mandatory=$true)][string]$Candidate,[switch]$DirectBoundaryDiagnostic)
# Disposable runner only: verify real details-view header drag and persisted width.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true') {
    throw 'Run this synthetic desktop test on a disposable GitHub Actions runner.'
}
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing, System.Windows.Forms
Add-Type -ReferencedAssemblies System.Drawing @'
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
    [StructLayout(LayoutKind.Sequential)]
    private struct CursorInfo { public uint size, flags; public IntPtr cursor; public Point position; }
    [DllImport("user32.dll")] private static extern bool GetCursorInfo(ref CursorInfo info);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] private static extern IntPtr LoadCursor(IntPtr instance,IntPtr name);
    [DllImport("user32.dll")] private static extern IntPtr GetDC(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr hwnd,IntPtr dc);
    [DllImport("gdi32.dll")] private static extern uint GetPixel(IntPtr dc,int x,int y);
    public static bool HorizontalCursor() {
        var c=new CursorInfo { size=(uint)Marshal.SizeOf(typeof(CursorInfo)) };
        return GetCursorInfo(ref c) && c.cursor==LoadCursor(IntPtr.Zero,new IntPtr(32644));
    }
    // The actual header resize handle paints a 4px-wide RGB(100,150,200)
    // stripe while hovered. The cursor alone cannot identify its center.
    public static int PaintedHeaderCenter(int approximateX,int y) {
        IntPtr dc=GetDC(IntPtr.Zero);
        if (dc==IntPtr.Zero) return -1;
        try {
            int count=0, sum=0;
            for(int x=approximateX-10;x<=approximateX+10;x++) {
                uint c=GetPixel(dc,x,y);
                if(c==uint.MaxValue) continue;
                int r=(int)(c&255),g=(int)((c>>8)&255),b=(int)((c>>16)&255);
                if(Math.Abs(r-100)<=15 && Math.Abs(g-150)<=15 && Math.Abs(b-200)<=15) {count++;sum+=x;}
            }
            return count>=2 ? (int)Math.Round((double)sum/count) : -1;
        } finally { ReleaseDC(IntPtr.Zero,dc); }
    }
    // Match the actual rendered date caption, not metadata or UIA geometry.
    // The reference mask preserves the glyph silhouette under small subpixel
    // positioning changes; require a strong match in the post-drag image.
    public static int[] MatchCaption(string before,string after,int refX,int refY,int width,int height,int minX,int maxX) {
        using(var a=new System.Drawing.Bitmap(before))
        using(var b=new System.Drawing.Bitmap(after)) {
            bool[,] reference=new bool[width,height]; int darkCount=0;
            for(int i=0;i<width;i++) for(int j=0;j<height;j++) {
                var c=a.GetPixel(refX+i,refY+j);
                reference[i,j]=c.R<185 && c.G<185 && c.B<185;
                if(reference[i,j]) darkCount++;
            }
            if(darkCount<20) return new int[]{-1,-1,0,darkCount};
            double best=-1; int bestX=-1,bestY=-1;
            for(int x=Math.Max(0,minX);x<=Math.Min(maxX,b.Width-width);x++) for(int y=Math.Max(0,refY-2);y<=Math.Min(refY+2,b.Height-height);y++) {
                int hit=0,total=0;
                for(int i=0;i<width;i++) for(int j=0;j<height;j++) {
                    var c=b.GetPixel(x+i,y+j); bool dark=c.R<185 && c.G<185 && c.B<185;
                    if(dark || reference[i,j]) total++;
                    if(dark && reference[i,j]) hit++;
                }
                double score=total==0?0:(double)hit/total;
                if(score>best) {best=score;bestX=x;bestY=y;}
            }
            return new int[]{bestX,bestY,(int)Math.Round(1000*best),darkCount};
        }
    }
    public static bool ResizeFixtureWindow(IntPtr hwnd,int left,int top,int width,int height) {
        return SetWindowPos(hwnd,IntPtr.Zero,left,top,width,height,0x0014);
    }
    public static bool OwnPoint(IntPtr hwnd, int x, int y) {
        return GetAncestor(WindowFromPoint(new Point { X=x,Y=y }), 2)==hwnd;
    }
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, int data, UIntPtr extra);
}
'@
$null = [LocalSearchCapture]::SetThreadDpiAwarenessContext([IntPtr](-4))
$os = Get-CimInstance Win32_OperatingSystem
if ($os.Caption -notlike '*Windows*') { throw 'Capture must use a Windows desktop runner.' }
Write-Host "$($os.Caption) build $($os.BuildNumber)"




$uid=[Guid]::NewGuid().ToString('N')
$local=[Environment]::GetFolderPath('LocalApplicationData')
$fixture=New-Item -ItemType Directory -Path (Join-Path $local "BD-Columns-$uid")
$edited=New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'Edited')
$other=New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'Untouched')
foreach ($directory in @($edited,$other)) {
    foreach ($name in @('Alpha','Bravo-file-with-a-deliberately-long-name-to-test-manual-shrinking','Charlie')) { [IO.File]::WriteAllText((Join-Path $directory.FullName "$name.txt"),"Synthetic $name") }
}
$rootApp=@(Get-ChildItem -LiteralPath $Candidate -Recurse -Filter 'mtt-file-manager.exe' -File)
if ($rootApp.Count -ne 1) { throw 'Expected precisely one release executable.' }
$exe=$rootApp[0].FullName
Write-Host "App SHA256: $((Get-FileHash -LiteralPath $exe).Hash)"
$state=Join-Path $local 'MTT-File-Manager\state\app_state.db'
if (Test-Path -LiteralPath $state) { throw 'Expected blank profile on its own disposable runner.' }
$env:BD_COLUMN_STATE=$state
@'
import json, os, sqlite3
from pathlib import Path
p=Path(os.environ['BD_COLUMN_STATE'])
p.parent.mkdir(parents=True,exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute('CREATE TABLE user_preferences (key TEXT PRIMARY KEY,value TEXT)')
    db.executemany('INSERT INTO user_preferences VALUES (?,?)', [
        ('language','ko-KR'),('theme_mode','light'),('view_mode','list'),
        ('interface_scale','1'),('list_stripes_enabled','false'),
        ('show_preview_panel','false'),('hover_preview','false'),
        ('dual_panel_enabled','false'),('minimize_to_tray','false'),
        ('window_is_maximized','false'),('window_width','1100'),('window_height','700'),
        ('list_column_size_mode','auto'),('sidebar_width','200'),
    ])
    def cols(names):
        return {'columns':[{'id':name,'visible':True,'width':300.0 if name=='Name' else 160.0} for name in names]}
    db.execute('INSERT INTO user_preferences VALUES (?,?)',('list_columns',json.dumps({'files':cols(['Name','Date','Type','Size']),'computer':cols(['Name','TotalSpace','FreeSpace']),'recycle_bin':cols(['Name','Date','Type','Size'])})))
'@ | python -
if ($LASTEXITCODE) { throw 'Profile fixture setup failed.' }
$out=New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE 'column-resize-proof') -Force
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
        if ($vk) {
            # Winit can sample modifier state during a later frame. Keep the key
            # down until both pointer events have been processed by the actual app.
            Start-Sleep -Milliseconds 500
            if ([LocalSearchCapture]::GetAsyncKeyState($vk) -ge 0) { throw "Modifier $Modifier unexpectedly released." }
        }
    } finally { if ($vk) { [LocalSearchCapture]::keybd_event([byte]$vk,0,2,[UIntPtr]::Zero) } }
}

function Capture-Proof([IntPtr]$Handle,[string]$Phase) {
    $null=[LocalSearchCapture]::DwmFlush()
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) { throw 'Expected candidate foreground.' }
    $r=Get-WindowBounds $Handle
    $screen=[Windows.Forms.Screen]::FromHandle($Handle).Bounds
    $rect=[Drawing.Rectangle]::Intersect($screen,[Drawing.Rectangle]::FromLTRB($r.Left,$r.Top,$r.Right,$r.Bottom))
    $bitmap=[Drawing.Bitmap]::new($rect.Width,$rect.Height)
    $graphics=[Drawing.Graphics]::FromImage($bitmap)
    try {
        $graphics.CopyFromScreen($rect.Left,$rect.Top,0,0,$rect.Size)
        $bitmap.Save((Join-Path $out.FullName "$Phase.png"),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $graphics.Dispose();$bitmap.Dispose() }
}
function Read-Preference([string]$Name) {
    $env:BD_COLUMN_PREF=$Name
    $raw=@'
import os,sqlite3
with sqlite3.connect(os.environ['BD_COLUMN_STATE'],timeout=2) as db:
    result=db.execute('select value from user_preferences where key=?',(os.environ['BD_COLUMN_PREF'],)).fetchone()
    print(result[0] if result else '')
'@ | python -
    if ($LASTEXITCODE) { throw 'Could not query synthetic preference.' }
    return ($raw -join '')
}
function Read-Widths([string]$Directory) {
    $env:BD_WIDTH_FOLDER='location:'+$Directory.TrimEnd('\').ToLowerInvariant()
    $result=@'
import json, os, sqlite3
with sqlite3.connect(os.environ['BD_COLUMN_STATE'],timeout=2) as db:
    rows=db.execute('select column_id,width from folder_column_widths where location=?',(os.environ['BD_WIDTH_FOLDER'],)).fetchall()
    print(json.dumps({json.loads(k):v for k,v in rows}))
'@ | python -
    if ($LASTEXITCODE) { throw 'Could not read synthetic per-folder widths.' }
    return (($result -join '') | ConvertFrom-Json)
}
function Wait-Width([string]$Directory,[double]$Expected) {
    $end=[DateTime]::UtcNow.AddSeconds(7)
    do {
        $widths=Read-Widths $Directory
        if ($null -ne $widths.Name -and [Math]::Abs([double]$widths.Name-$Expected) -le 5) { return $widths }
        Start-Sleep -Milliseconds 250
    } while ([DateTime]::UtcNow -lt $end)
    throw "Persisted name width not near $Expected, actual=$($widths | ConvertTo-Json -Compress)."
}
function Assert-Near([double]$Actual,[double]$Expected,[double]$Tolerance,[string]$Meaning) {
    if ([Math]::Abs($Actual-$Expected) -gt $Tolerance) { throw "$Meaning actual=$Actual expected=$Expected tolerance=$Tolerance." }
    Write-Host "$Meaning actual=$Actual expected=$Expected"
}
function Header-Geometry([IntPtr]$Handle) {
    $r=Get-WindowBounds $Handle
    # The exact same release's selection proof supplies the actual named
    # UIA row bounds, irrespective of toolbar/window maximization geometry.
    $alpha=Wait-Visible $Handle 'Alpha.txt'
    $b=$alpha.Current.BoundingRectangle
    if ($b.IsEmpty -or $b.Width -lt 250 -or $b.Top -lt $r.Top+115) { throw "Expected real Details row, got $b" }
    $origin=[int]($b.Left-$r.Left)
    $rowTop=[int]($b.Top-$r.Top)
    Write-Host "Actual Details list origin=$origin, first row top=$rowTop bounds=$b"
    [PSCustomObject]@{Origin=$origin;Rows=@(($rowTop-20),($rowTop-15),($rowTop-25),($rowTop-30))}
}
function Scan-Boundary([IntPtr]$Handle,[int]$Approximate,[int[]]$Rows) {
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) { throw 'Candidate not foreground.' }
    $r=Get-WindowBounds $Handle
    # Probe the visible header around its actual saved geometry. The OS
    # horizontal cursor is the primary evidence; a visible painted marker
    # corroborates it when GPU compositor color sampling is available.
    $offsets=@(0,-4,4,-8,8,-12,12,-16,16,-20,20)
    foreach($y in $Rows) {
        foreach($offset in $offsets) {
            $x=$Approximate+$offset
            if ($x -lt 0 -or $x -gt $r.Right-$r.Left-25 -or -not [LocalSearchCapture]::OwnPoint($Handle,$r.Left+$x,$r.Top+$y)) { continue }
            $null=[LocalSearchCapture]::SetCursorPos($r.Left+$x,$r.Top+$y)
            Start-Sleep -Milliseconds 240
            if (-not [LocalSearchCapture]::HorizontalCursor()) { continue }
            $paint=[LocalSearchCapture]::PaintedHeaderCenter($r.Left+$x,$r.Top+$y)
            if ($paint -ge 0) { $center=$paint-$r.Left }
            else {
                # Measure the center of the contiguous real 8px resize
                # hitbox instead of assuming a particular rendered RGB.
                $low=$x; $high=$x
                foreach($direction in @(-1,1)) {
                    for($i=1;$i -le 11;$i++) {
                        $next=$x+$direction*$i
                        $null=[LocalSearchCapture]::SetCursorPos($r.Left+$next,$r.Top+$y)
                        Start-Sleep -Milliseconds 120
                        if (-not [LocalSearchCapture]::HorizontalCursor()) { break }
                        if ($direction -lt 0) { $low=$next } else { $high=$next }
                    }
                }
                if ($high-$low -lt 3 -or $high-$low -gt 12) { continue }
                $center=[int][Math]::Round(($low+$high)/2.0)
            }
            $null=[LocalSearchCapture]::SetCursorPos($r.Left+$center,$r.Top+$y)
            Start-Sleep -Milliseconds 300
            if ([LocalSearchCapture]::HorizontalCursor()) {
                Write-Host "Actual resize cursor center=$center, y=$y, painted_marker=$($paint -ge 0), expected=$Approximate"
                return [PSCustomObject]@{X=$center;Y=$y}
            }
        }
    }
    throw "No stable real header-resize cursor near x=$Approximate, rows=$($Rows -join ',')."
}
function Measure-Columns([IntPtr]$Handle,[double]$ExpectedWidth=0,[double]$ExpectedDateWidth=0) {
    $geometry=Header-Geometry $Handle
    if ($ExpectedWidth -le 0) { $ExpectedWidth=[double](Read-Preference 'list_col_name_width') }
    if ($ExpectedDateWidth -le 0) { $ExpectedDateWidth=[double](Read-Preference 'list_col_date_width') }
    if ($ExpectedWidth -lt 100 -or $ExpectedDateWidth -lt 64) { throw "Missing actual persisted automatic geometry Name=$ExpectedWidth Date=$ExpectedDateWidth" }
    $first=Scan-Boundary $Handle ([int]($geometry.Origin+$ExpectedWidth)) $geometry.Rows
    $second=Scan-Boundary $Handle ([int]($first.X+$ExpectedDateWidth)) @($first.Y)
    Write-Host "Actual Name/Date boundaries: x=$($first.X)/$($second.X), y=$($first.Y), origin=$($geometry.Origin)"
    [PSCustomObject]@{NameRight=$first.X;DateRight=$second.X;Y=$first.Y;Origin=$geometry.Origin}
}
function Drag-Boundary([IntPtr]$Handle,[int]$From,[int]$To,[int]$Y,[switch]$Diagnostic) {
    Move-Real $Handle $From $Y
    Start-Sleep -Milliseconds 140
    $r=Get-WindowBounds $Handle
    if (-not $Diagnostic -and -not [LocalSearchCapture]::HorizontalCursor()) {
        throw 'Pointer is not on actual header separator.'
    }
    [LocalSearchCapture]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
    Start-Sleep -Milliseconds 150
    try {
        for ($i=1;$i -le 12;$i++) {
            if ([LocalSearchCapture]::GetAsyncKeyState(1) -ge 0) { throw 'Native mouse button not held.' }
            $x=[int]($From+($To-$From)*$i/12.0)
            Move-Real $Handle $x $Y
            Start-Sleep -Milliseconds 42
        }
        Start-Sleep -Milliseconds 180
    } finally { [LocalSearchCapture]::mouse_event(4,0,0,0,[UIntPtr]::Zero) }
    Start-Sleep -Milliseconds 750
}
function Open-Fixture([string]$Directory,[bool]$Maximize) {
    $process=Start-Process -FilePath $exe -ArgumentList @('--open-folder',('"{0}"' -f $Directory)) -WorkingDirectory (Split-Path $exe) -PassThru
    $hwnd=[IntPtr]::Zero
    for($i=0;$i -lt 45;$i++){
        $process.Refresh()
        if($process.HasExited) { throw "Candidate exited: $($process.ExitCode)" }
        $hwnd=[LocalSearchCapture]::FindVisibleMainWindow([uint32]$process.Id)
        if($hwnd -ne [IntPtr]::Zero) { break }
        Start-Sleep -Seconds 1
    }
    if($hwnd -eq [IntPtr]::Zero) { throw 'No candidate window.' }
    if($Maximize){$null=[LocalSearchCapture]::ShowWindowAsync($hwnd,3)}
    Ensure-Foreground $hwnd $process.Id
    $null=Wait-Visible $hwnd '3개 항목'
    Start-Sleep -Seconds 2
    if([LocalSearchCapture]::GetDpiForWindow($hwnd) -ne 96) { throw 'Expected 96-DPI proof desktop.' }
    return [PSCustomObject]@{Process=$process;Handle=$hwnd}
}
function Close-ByX($Instance) {
    $h=$Instance.Handle
    Ensure-Foreground $h $Instance.Process.Id
    $r=Get-WindowBounds $h
    # Native pointer press on the visible app's upper-right title-bar X.
    Click-Real $h ($r.Right-$r.Left-30) 26
    if (-not $Instance.Process.WaitForExit(12000)) { throw 'Actual title-bar X did not close the fixture app.' }
}
function Resize-Window($Instance,[int]$Width) {
    $h=$Instance.Handle
    $null=[LocalSearchCapture]::ShowWindowAsync($h,9)
    Start-Sleep -Milliseconds 300
    $screen=[Windows.Forms.Screen]::FromHandle($h).WorkingArea
    $w=[Math]::Min($Width,$screen.Width-24)
    $hgt=[Math]::Min(690,$screen.Height-24)
    if ($w -lt 800 -or $hgt -lt 520) { throw 'No safe second fixture window size.' }
    if (-not [LocalSearchCapture]::ResizeFixtureWindow($h,$screen.Left+8,$screen.Top+8,$w,$hgt)) {
        throw 'Could not resize actual fixture window.'
    }
    Ensure-Foreground $h $Instance.Process.Id
    Start-Sleep -Seconds 2
    $r=Get-WindowBounds $h
    Write-Host "Actual resized window $($r.Right-$r.Left)x$($r.Bottom-$r.Top)."
}
$instance=$null
try {
    $instance=Open-Fixture $edited.FullName $true
    $h=$instance.Handle
    Capture-Proof $h '00-actual-fixture-before-scan'
    if ($DirectBoundaryDiagnostic) {
        # The previous actual capture establishes the exact separator on this
        # disposable fixture. Compute that same boundary from the current
        # named row and stored autofit width; click/drag it even if an OS cursor
        # handle differs between processes. Require actual changed pixels AND
        # the persisted minimum. This path cannot pass on predicted geometry.
        $geometry=Header-Geometry $h
        $width=[double](Read-Preference 'list_col_name_width')
        if ($width -lt 180) { throw "Expected wide auto column, got $width" }
        $r=Get-WindowBounds $h
        $screen=[Windows.Forms.Screen]::FromHandle($h).Bounds
        $clip=[Drawing.Rectangle]::Intersect($screen,[Drawing.Rectangle]::FromLTRB($r.Left,$r.Top,$r.Right,$r.Bottom))
        $boundary=[int]($geometry.Origin+$width)
        $y=[int]($geometry.Rows[0])
        # Save the actual initial caption image with the pointer out of header.
        Move-Real $h ($geometry.Origin+180) 340
        Start-Sleep -Milliseconds 400
        Capture-Proof $h '01-direct-before'
        Write-Host "DIAGNOSTIC actual physical drag from $boundary,$y to $($geometry.Origin+60),$y; autofit width=$width"
        Drag-Boundary $h ($boundary-1) ($geometry.Origin+60) $y -Diagnostic
        Move-Real $h ($geometry.Origin+180) 340
        Start-Sleep -Milliseconds 400
        Capture-Proof $h '02-direct-after'
        $refX=$r.Left+$boundary+6-$clip.Left
        $refY=$r.Top+$y-10-$clip.Top
        $expected=$r.Left+$geometry.Origin+100+6-$clip.Left
        $match=[LocalSearchCapture]::MatchCaption((Join-Path $out.FullName '01-direct-before.png'),(Join-Path $out.FullName '02-direct-after.png'),$refX,$refY,68,20,$expected-24,$refX+20)
        $widths=Read-Widths $edited.FullName
        [ordered]@{before_name_width=$width;actual_date_caption_before=$refX;expected_date_caption_after=$expected;matched_date_caption_after=$match[0];match_score=$match[2];dark_pixels=$match[3];persisted=$widths} |
            ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $out.FullName 'actual-drag-diagnostic.json') -Encoding UTF8
        Write-Host "Actual caption before=$refX after=$($match[0]), expected=$expected match=$($match[2])/1000; persisted=$($widths | ConvertTo-Json -Compress)"
        if ($match[2] -lt 600 -or [Math]::Abs($match[0]-$expected) -gt 7) { throw 'Name drag did not move the actual rendered Date caption to the expected minimum.' }
        $null=Wait-Width $edited.FullName 100
        Write-Host 'PASS direct physical drag to minimum: actual Date pixels shifted and durable per-folder Name width=100. Full widen/reopen proof is a separate check.'
        Close-ByX $instance
        $instance=$null
        return
    }
    $initial=Measure-Columns $h
    Capture-Proof $h '01-before-drag'
    $autoWidth=[double](Read-Preference 'list_col_name_width')
    # Verify actual Name origin rather than assuming the first cursor hit.
    $origin=$initial.Origin
    Assert-Near ($initial.NameRight-$origin) $autoWidth 6 'Initial automatic Name geometry'
    $dateWidth=$initial.DateRight-$initial.NameRight
    if($origin -lt 150 -or $origin -gt 285 -or $autoWidth -lt 180) {
        throw "Unexpected auto-fit geometry: width=$autoWidth origin=$origin."
    }
    # Drag past the existing 100-point minimum. The visible header must stop
    # at that minimum, not bounce back to its automatic full-window width.
    Drag-Boundary $h $initial.NameRight ($origin+60) $initial.Y
    $narrow=Measure-Columns $h 100 $dateWidth
    Assert-Near ($narrow.NameRight-$origin) 100 5 'Visible minimum Name width'
    Assert-Near ($initial.DateRight-$narrow.DateRight) ($initial.NameRight-$narrow.NameRight) 6 'Following Date separator moved left with Name'
    $savedNarrow=Wait-Width $edited.FullName 100
    Assert-Near ([double]$savedNarrow.Date) ($narrow.DateRight-$narrow.NameRight) 6 'Preserved actual Date width'
    Capture-Proof $h '02-minimum-shrink'

    Drag-Boundary $h $narrow.NameRight ($narrow.NameRight+80) $narrow.Y
    $wider=Measure-Columns $h 180 $dateWidth
    Assert-Near ($wider.NameRight-$narrow.NameRight) 80 6 'Manual widening'
    Assert-Near ($wider.DateRight-$narrow.DateRight) 80 6 'Date follows widening'
    $saved=Wait-Width $edited.FullName 180
    Capture-Proof $h '03-manual-wider'

    $before=Get-WindowBounds $h
    Resize-Window $instance 900
    $after=Get-WindowBounds $h
    if ([Math]::Abs(($before.Right-$before.Left)-($after.Right-$after.Left)) -lt 70) { throw 'Window size did not actually change.' }
    $resized=Measure-Columns $h 180 $dateWidth
    Assert-Near ($resized.NameRight-$resized.Origin) ($wider.NameRight-$wider.Origin) 6 'Name separator ignores viewport resize'
    Assert-Near ($resized.DateRight-$resized.NameRight) ($wider.DateRight-$wider.NameRight) 6 'Date width ignores viewport resize'
    Capture-Proof $h '04-window-resized'
    Close-ByX $instance
    $instance=$null
    $savedAfterClose=Wait-Width $edited.FullName 180

    $instance=Open-Fixture $edited.FullName $false
    Resize-Window $instance 900
    $restored=Measure-Columns $instance.Handle 180 $dateWidth
    Assert-Near ($restored.NameRight-$restored.Origin) ($resized.NameRight-$resized.Origin) 6 'Reopened actual Name boundary'
    Assert-Near ($restored.DateRight-$restored.NameRight) ($resized.DateRight-$resized.NameRight) 6 'Reopened actual Date width'
    Capture-Proof $instance.Handle '05-after-X-reopen'
    if ((Read-Preference 'list_column_size_mode') -cne 'auto') { throw 'Manual folder drag changed the global automatic preference.' }
    Close-ByX $instance
    $instance=$null

    $instance=Open-Fixture $other.FullName $true
    $untouched=Measure-Columns $instance.Handle
    Assert-Near ($untouched.NameRight-$untouched.Origin) ($initial.NameRight-$initial.Origin) 18 'Untouched sibling still autofits'
    $otherWidths=Read-Widths $other.FullName
    if (@($otherWidths.PSObject.Properties).Count -ne 0) { throw 'Viewing the untouched sibling created manual widths.' }
    Capture-Proof $instance.Handle '06-untouched-auto-folder'
    [ordered]@{
        before=$initial; narrow=$narrow; wider=$wider; resized=$resized; reopened=$restored; untouched=$untouched;
        saved_narrow=$savedNarrow; saved_wider=$savedAfterClose
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $out.FullName 'column-positions.json') -Encoding UTF8
    Write-Host 'PASS actual header drag left to minimum, expand, neighbor displacement, resize, X/reopen, per-folder persistence and untouched automatic folder.'
    Close-ByX $instance
    $instance=$null
} catch {
    if ($instance -and -not $instance.Process.HasExited -and [LocalSearchCapture]::GetForegroundWindow() -eq $instance.Handle) {
        try { Capture-Proof $instance.Handle 'failure-actual-window' } catch { Write-Warning "Capture failure: $_" }
    }
    throw
} finally {
    if ($instance -and -not $instance.Process.HasExited) {
        $null=$instance.Process.CloseMainWindow()
        if (-not $instance.Process.WaitForExit(8000)) {
            $instance.Process.Kill()
            $instance.Process.WaitForExit()
        }
    }
}
