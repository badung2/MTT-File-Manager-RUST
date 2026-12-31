# Real remote-drive tree expansion/scroll/resize proof on a clean Windows CI desktop.
# SFTP/WebDAV mounts share BD Explorer's DRIVE_REMOTE render path. Use only
# disposable, same-host SMB shares; no external servers or account credentials.
param([Parameter(Mandatory=$true)][string]$Candidate,
      [Parameter(Mandatory=$true)][switch]$DisposableCi,
      [switch]$ExpectClippedBaseline)
$ErrorActionPreference='Stop'
if (-not $DisposableCi -or $env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP -or -not $env:GITHUB_WORKSPACE) {
    throw 'Run only on a clean disposable Windows Actions desktop.'
}
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'The isolated loopback mapped-drive fixture requires the runner administrator.'
}
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { throw 'Run with powershell.exe -STA -File.' }
Add-Type -AssemblyName @('UIAutomationClient','UIAutomationTypes','System.Drawing','System.Windows.Forms')
Add-Type -ReferencedAssemblies System.Drawing @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
public static class SidebarFillProbe {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left,Top,Right,Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X,Y; }
    public sealed class Band { public int Top,Bottom; public double Center {get{return (Top+Bottom)/2.0;}} }
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern bool GetClientRect(IntPtr hwnd,out Rect rect);
    [DllImport("user32.dll")] private static extern bool ClientToScreen(IntPtr hwnd,ref Point point);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hwnd,int command);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hwnd,IntPtr after,int x,int y,int w,int h,uint flags);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr hwnd,uint flags);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] private static extern int GetWindowText(IntPtr hwnd,StringBuilder text,int count);
    private delegate bool EnumProc(IntPtr hwnd,IntPtr data);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumProc callback,IntPtr data);
    [DllImport("user32.dll")] private static extern void mouse_event(uint flags,uint dx,uint dy,int data,UIntPtr extra);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode)] public static extern uint GetDriveType(string root);
    [DllImport("dwmapi.dll")] public static extern int DwmFlush();
    public static IntPtr FindMain(uint expectedPid){
        IntPtr result=IntPtr.Zero;
        EnumWindows((hwnd,_)=>{
            uint pid;GetWindowThreadProcessId(hwnd,out pid);
            var title=new StringBuilder(256);GetWindowText(hwnd,title,title.Capacity);
            if(pid!=expectedPid || !IsWindowVisible(hwnd) || !title.ToString().Contains("BD Explorer"))return true;
            result=hwnd;return false;
        },IntPtr.Zero);
        return result;
    }
    public static Rect Client(IntPtr hwnd) {
        Rect r;Point p=new Point();
        if(!GetClientRect(hwnd,out r) || !ClientToScreen(hwnd,ref p))throw new InvalidOperationException("No real client bounds");
        return new Rect {Left=p.X,Top=p.Y,Right=p.X+r.Right,Bottom=p.Y+r.Bottom};
    }
    public static bool OwnPoint(IntPtr hwnd,int x,int y) {
        return GetAncestor(WindowFromPoint(new Point{X=x,Y=y}),2)==hwnd;
    }
    public static void Focus(IntPtr hwnd){
        for(int i=0;i<4 && GetForegroundWindow()!=hwnd;i++){
            SetForegroundWindow(hwnd);Thread.Sleep(350);
        }
        if(GetForegroundWindow()!=hwnd){
            SetWindowPos(hwnd,new IntPtr(-1),0,0,0,0,0x0013);Thread.Sleep(400);
            Rect r=Client(hwnd);int x=r.Left+Math.Min(850,(r.Right-r.Left)-30),y=r.Bottom-70;
            if(!OwnPoint(hwnd,x,y))throw new InvalidOperationException("Could not focus verified app");
            SetCursorPos(x,y);mouse_event(2,0,0,0,UIntPtr.Zero);Thread.Sleep(80);mouse_event(4,0,0,0,UIntPtr.Zero);
            Thread.Sleep(400);
        }
        if(GetForegroundWindow()!=hwnd)throw new InvalidOperationException("BD Explorer not foreground");
    }
    public static void Resize(IntPtr hwnd,int height){
        ShowWindowAsync(hwnd,9);Thread.Sleep(450);
        if(!SetWindowPos(hwnd,IntPtr.Zero,30,20,960,height,0x0014))throw new InvalidOperationException("Native window resize failed");
        Thread.Sleep(900);Focus(hwnd);
    }
    // Keep geometry screenshots neutral after physical pointer input.
    // The 96-DPI fixture's right toolbar gutter is blank at both 960 and
    // 1024px widths. Park there rather than near the bottom window/taskbar
    // boundary, allowing transient opening/resize bounds to settle.
    public static void Park(IntPtr hwnd) {
        DateTime deadline=DateTime.UtcNow.AddSeconds(5);
        string last="";
        do {
            Rect r=Client(hwnd);
            int width=r.Right-r.Left,height=r.Bottom-r.Top;
            if(width>=900 && height>=130){
                int y=r.Top+104;
                foreach(int x in new[]{r.Right-48,r.Right-96,r.Right-144}){
                    IntPtr foreground=GetForegroundWindow();
                    IntPtr hit=GetAncestor(WindowFromPoint(new Point{X=x,Y=y}),2);
                    last=String.Format("candidate={0},{1}; client={2},{3},{4},{5}; foreground={6}; hitRoot={7}; expectedRoot={8}",
                        x,y,r.Left,r.Top,r.Right,r.Bottom,foreground,hit,hwnd);
                    if(foreground!=hwnd || hit!=hwnd || !SetCursorPos(x,y))continue;
                    Thread.Sleep(350);
                    Point actual;
                    if(GetCursorPos(out actual) && actual.X==x && actual.Y==y &&
                        GetForegroundWindow()==hwnd && OwnPoint(hwnd,x,y)){
                        Console.WriteLine("Verified neutral toolbar parking point: "+last);
                        return;
                    }
                }
            }else{
                last=String.Format("waiting for fixture dimensions {0}x{1}",width,height);
            }
            Thread.Sleep(250);
        }while(DateTime.UtcNow<deadline);
        throw new InvalidOperationException("Unsafe/obscured pointer parking point: "+last);
    }
    private static void AssertScreenPointer(IntPtr hwnd,int x,int y) {
        Point actual;
        if(!GetCursorPos(out actual) || actual.X!=x || actual.Y!=y ||
            GetForegroundWindow()!=hwnd || !OwnPoint(hwnd,x,y))
            throw new InvalidOperationException("Physical pointer no longer at verified app point");
    }
    public static void AssertPointer(IntPtr hwnd,int x,int y) {
        Rect r=Client(hwnd);AssertScreenPointer(hwnd,x+r.Left,y+r.Top);
    }
    public static void Hover(IntPtr hwnd,int x,int y) {
        Rect r=Client(hwnd);x+=r.Left;y+=r.Top;
        if(GetForegroundWindow()!=hwnd || !OwnPoint(hwnd,x,y))throw new InvalidOperationException("Unsafe/obscured hover point");
        if(!SetCursorPos(x,y))throw new InvalidOperationException("Physical hover movement failed");
        AssertScreenPointer(hwnd,x,y);
    }
    public static void Click(IntPtr hwnd,int x,int y) {
        Rect r=Client(hwnd);x+=r.Left;y+=r.Top;
        if(GetForegroundWindow()!=hwnd || !OwnPoint(hwnd,x,y))throw new InvalidOperationException("Unsafe/obscured click point");
        if(!SetCursorPos(x,y))throw new InvalidOperationException("Physical click movement failed");
        Thread.Sleep(160);AssertScreenPointer(hwnd,x,y);
        mouse_event(2,0,0,0,UIntPtr.Zero);Thread.Sleep(90);mouse_event(4,0,0,0,UIntPtr.Zero);Thread.Sleep(180);Park(hwnd);
    }
    public static void Wheel(IntPtr hwnd,int x,int y,int delta){
        Rect r=Client(hwnd);x+=r.Left;y+=r.Top;
        if(GetForegroundWindow()!=hwnd || !OwnPoint(hwnd,x,y))throw new InvalidOperationException("Unsafe/obscured wheel point");
        SetCursorPos(x,y);Thread.Sleep(100);mouse_event(0x0800,0,0,delta,UIntPtr.Zero);Thread.Sleep(120);
    }
    public static Bitmap Capture(IntPtr hwnd){
        if(GetForegroundWindow()!=hwnd)throw new InvalidOperationException("Screenshot not verified foreground");
        DwmFlush();Rect r=Client(hwnd);var bmp=new Bitmap(r.Right-r.Left,r.Bottom-r.Top);
        using(var g=Graphics.FromImage(bmp)) g.CopyFromScreen(r.Left,r.Top,0,0,bmp.Size);
        return bmp;
    }
    // The selected root is a broad dark-theme blue fill. Folder icons in the
    // same actual native sidebar are yellow and live in the indented icon lane.
    // Do not use UIA guessed labels for owner-painted controls.
    // The actual dark selection is RGB(40,60,90). The long remote volume
    // label covers part of its 108px scan lane; genuine selection pixels
    // remain between and around the letters (observed minimum 43 on CI).
    static bool Blue(Color c) {return Math.Abs(c.R-40)<=3 && Math.Abs(c.G-60)<=3 && Math.Abs(c.B-90)<=3;}
    static bool Yellow(Color c) {return c.R>=175 && c.G>=105 && c.B<=145 && c.R-c.B>=45 && c.G-c.B>=25;}
    public static int[] DetailsInsets(Bitmap bmp,int sidebarWidth,int rowTop,int rowBottom){
        int line=-1,best=0,icon=-1,header=-1;
        int bottom=Math.Min(bmp.Height,rowTop+100);
        for(int x=sidebarWidth-8;x<=sidebarWidth+8;x++){
            int hits=0;
            for(int y=rowTop;y<bottom;y++){
                Color c=bmp.GetPixel(x,y);
                if(c.R==c.G && c.G==c.B && c.R>=bmp.GetPixel(x-1,y).R+8 &&
                    c.R>=bmp.GetPixel(x+1,y).R+8)hits++;
            }
            if(hits>best){best=hits;line=x;}
        }
        if(line<0 || best<(bottom-rowTop)*0.75) return new int[]{-1,-1,-1};
        for(int x=line+1;x<=line+46;x++){
            int ih=0,hh=0;
            for(int y=rowTop;y<rowBottom;y++)if(Yellow(bmp.GetPixel(x,y)))ih++;
            for(int y=rowTop-27;y<rowTop-4;y++){
                Color c=bmp.GetPixel(x,y);
                if(Math.Max(c.R,Math.Max(c.G,c.B))>=110)hh++;
            }
            if(icon<0 && ih>=4)icon=x-line;
            if(header<0 && hh>=2)header=x-line;
        }
        return new int[]{line,icon,header};
    }
    public static int HoverDifferences(Bitmap before,Bitmap hover,int rowCenter){
        if(before.Size!=hover.Size)throw new ArgumentException("Hover frames have different client sizes");
        int changed=0;
        for(int y=Math.Max(125,rowCenter-190);y<Math.Min(before.Height-22,rowCenter+210);y++){
            if(Math.Abs(y-rowCenter)<=18)continue; // Allow the row's own highlight.
            for(int x=40;x<Math.Min(before.Width,600);x++){
                Color a=before.GetPixel(x,y),b=hover.GetPixel(x,y);
                if(Math.Abs(a.R-b.R)>12 || Math.Abs(a.G-b.G)>12 || Math.Abs(a.B-b.B)>12)changed++;
            }
        }
        return changed;
    }
    public static Band[] Bands(Bitmap bmp,bool selected,int y0,int y1) {
        int minX=selected?180:32, maxX=selected?288:77;
        int needed=selected?32:5;
        var bands=new List<Band>();int top=-1,last=-1;
        for(int y=Math.Max(0,y0);y<Math.Min(bmp.Height,y1);y++){
            int hits=0;for(int x=minX;x<Math.Min(maxX,bmp.Width);x++){
                Color c=bmp.GetPixel(x,y);if(selected?Blue(c):Yellow(c))hits++;
            }
            if(hits>=needed){
                if(top<0)top=y;
                last=y;
            }else if(top>=0 && y-last>2){
                int size=last-top+1;
                if(size>=(selected?22:6) && size<=(selected?42:23))bands.Add(new Band{Top=top,Bottom=last+1});
                top=-1;
            }
        }
        if(top>=0){
            int size=last-top+1;
            if(size>=(selected?22:6) && size<=(selected?42:23))bands.Add(new Band{Top=top,Bottom=last+1});
        }
        return bands.ToArray();
    }
}
'@
$null=[SidebarFillProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
$out=New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE 'sidebar-network-fill-proof') -Force
$rootApp=@(Get-ChildItem -LiteralPath $Candidate -Recurse -Filter 'mtt-file-manager.exe' -File)
if ($rootApp.Count -ne 1) {throw 'Expected exactly one candidate app.'}
$exe=$rootApp[0].FullName
$profile=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager\state\app_state.db'
if(Test-Path -LiteralPath $profile){throw 'Expected clean disposable app profile.'}
foreach($root in @('Y:\','Z:\')){
    if([SidebarFillProbe]::GetDriveType($root) -ne 1 -or (Test-Path $root)){throw "$root is already assigned; refusing fixture."}
}
$proof=[ordered]@{
    CandidateSHA256=(Get-FileHash -LiteralPath $exe).Hash
    Windows=(Get-CimInstance Win32_OperatingSystem).Caption
    LegacyDrivesHeight=240; SidebarWidth=300; Mode='independent/no visible Tags'
    DriveTypes=[ordered]@{}; Observations=[Collections.Generic.List[object]]::new()
    Collapsed=$false; Expanded=$false; LastChildNavigation=$false; SecondDriveNavigation=$false
    BaselineClipping=$false; DetailsInsets=$null; SidebarHoverChangedPixels=$null
    Error=$null; Cleanup=[ordered]@{}
}
$fixture=New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ('BDLayout-'+[guid]::NewGuid().ToString('N')))
$fixtureY=New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'SFTP')
$fixtureZ=New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'WebDAV')
foreach($i in 0..19){
    $folder=New-Item -ItemType Directory -Path (Join-Path $fixtureY.FullName ('BDLayout-{0:D2}' -f $i))
    [IO.File]::WriteAllText((Join-Path $folder.FullName ('ChildProof-{0:D2}.txt' -f $i)),'Synthetic local fixture')
}
[IO.File]::WriteAllText((Join-Path $fixtureZ.FullName 'ProofOnZ.txt'),'Synthetic second mapped drive')
$shareY='BDLayoutY'+[guid]::NewGuid().ToString('N').Substring(0,8)
$shareZ='BDLayoutZ'+[guid]::NewGuid().ToString('N').Substring(0,8)
$shares=[Collections.Generic.List[string]]::new()
$mappings=[ordered]@{}
$app=$null;$hwnd=[IntPtr]::Zero
function Map-Fixture([string]$letter,[string]$share,[string]$path){
    if(Get-SmbShare -Name $share -ErrorAction SilentlyContinue){throw 'Unexpected share collision'}
    $null=New-SmbShare -Name $share -Path $path -FullAccess $identity.Name
    $shares.Add($share)
    # Same runner host, never an external service. The local elevated user
    # who created the fixture is also the mapped-share owner.
    $remote="\\$env:COMPUTERNAME\$share"
    $null=& net.exe use $letter $remote /persistent:no
    if($LASTEXITCODE){throw "Could not map local disposable $letter share."}
    $mappings[$letter]=$remote
    $type=[SidebarFillProbe]::GetDriveType("$letter\")
    if($type -ne 4){throw "$letter GetDriveTypeW=$type, expected DRIVE_REMOTE(4)."}
    $proof.DriveTypes[$letter]=$type
}
function Find-FileName([string]$name){
    $root=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
    $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$name)
    $el=$root.FindFirst([Windows.Automation.TreeScope]::Descendants,$condition)
    if($el -and -not $el.Current.IsOffscreen -and -not $el.Current.BoundingRectangle.IsEmpty){return $el}
}
function Wait-File([string]$name,[int]$seconds=20){
    $until=[DateTime]::UtcNow.AddSeconds($seconds)
    do{
        if($app.HasExited){throw 'Fixture app exited.'}
        $el=Find-FileName $name
        if($el){return $el}
        Start-Sleep -Milliseconds 250
    }while([DateTime]::UtcNow -lt $until)
    throw "Expected actual visible file list row $name."
}
function Save-Shot([string]$name) {
    $bmp=[SidebarFillProbe]::Capture($hwnd)
    try{$bmp.Save((Join-Path $out.FullName "$name.png"),[Drawing.Imaging.ImageFormat]::Png)}
    finally{$bmp.Dispose()}
}
function Assert-ListAndHover([int]$rowCenter) {
    $row=Wait-File 'BDLayout-00'
    $r=[SidebarFillProbe]::Client($hwnd)
    $bounds=$row.Current.BoundingRectangle
    $before=[SidebarFillProbe]::Capture($hwnd);$hover=$null
    try {
        $inset=[SidebarFillProbe]::DetailsInsets($before,300,[int]($bounds.Top-$r.Top),[int]($bounds.Bottom-$r.Top))
        $proof.DetailsInsets=[ordered]@{Dpi=96;DividerX=$inset[0];FolderIcon=$inset[1];NameHeader=$inset[2];ReferenceFolderIcon=20;ReferenceNameHeader=32}
        Write-Host ($proof.DetailsInsets | ConvertTo-Json -Compress)
        # Measured native Explorer reference image: x596/x608 vs divider x576.
        # Raster edge tolerance covers English Name versus the Korean reference.
        if($inset[0] -lt 0 -or [Math]::Abs($inset[1]-20) -gt 1 -or [Math]::Abs($inset[2]-32) -gt 2){
            throw 'Actual Details folder icon or Name header does not match the Explorer gutter.'
        }

        # Wait well beyond the former 0.3s drive-card delay, on the same real selected row.
        [SidebarFillProbe]::Hover($hwnd,100,$rowCenter)
        Start-Sleep -Milliseconds 1350
        $hover=[SidebarFillProbe]::Capture($hwnd)
        $hover.Save((Join-Path $out.FullName '01-parked-pointer-vs-drive-hover.png'),[Drawing.Imaging.ImageFormat]::Png)
        $changed=[SidebarFillProbe]::HoverDifferences($before,$hover,$rowCenter)
        $proof.SidebarHoverChangedPixels=$changed
        Write-Host "Actual held drive hover outside-row changed pixels: $changed"
        if($changed -gt 500){throw 'A visible overlay appeared outside the hovered sidebar drive row.'}
    } finally {
        $before.Dispose()
        if($hover){$hover.Dispose()}
        [SidebarFillProbe]::Park($hwnd)
    }
}
function Drive-Band {
    $bmp=[SidebarFillProbe]::Capture($hwnd)
    try{
        $bands=@([SidebarFillProbe]::Bands($bmp,$true,125,$bmp.Height-22))
        if($bands.Count -eq 1){return $bands[0]}
    }finally{$bmp.Dispose()}
}
function Wait-DriveBand {
    $until=[DateTime]::UtcNow.AddSeconds(12)
    do{$band=Drive-Band;if($band){return $band};Start-Sleep -Milliseconds 200}while([DateTime]::UtcNow -lt $until)
    Save-Shot 'failed-selected-root'
    throw 'Could not identify unique actual selected remote drive row.'
}
function Get-ChildBands([int]$from){
    $bmp=[SidebarFillProbe]::Capture($hwnd)
    try{@([SidebarFillProbe]::Bands($bmp,$false,$from,$bmp.Height-22))}
    finally{$bmp.Dispose()}
}
# Wheel interpolation and the sidebar's hover/scrollbar viewport can shift
# the tail after parking outside the sidebar. Keep the real pointer inside
# the target row and require consecutive identical live glyph-band geometry
# before clicking the last child or the following remote root.
function Wait-StableTailPoint([bool]$secondRoot){
    $deadline=[DateTime]::UtcNow.AddSeconds(12)
    $lastSignature=$null;$stable=0
    do{
        $before=@(Get-ChildBands 130)
        if($before.Count -ge 1){
            $r=[SidebarFillProbe]::Client($hwnd)
            $height=$r.Bottom-$r.Top
            $point=[int]$before[-1].Center
            if($secondRoot){$point+=31}
            if($point -ge 130 -and $point -lt $height-22){
                [SidebarFillProbe]::Hover($hwnd,100,$point)
                Start-Sleep -Milliseconds 300
                $after=@(Get-ChildBands 130)
                [SidebarFillProbe]::AssertPointer($hwnd,100,$point)
                $beforeSignature=($before | ForEach-Object { '{0}:{1}' -f $_.Top,$_.Bottom }) -join ','
                $afterSignature=($after | ForEach-Object { '{0}:{1}' -f $_.Top,$_.Bottom }) -join ','
                if($after.Count -eq $before.Count -and $beforeSignature -eq $afterSignature){
                    if($afterSignature -eq $lastSignature){$stable++}
                    else{$lastSignature=$afterSignature;$stable=1}
                    if($stable -ge 4){
                        Write-Host "Stable physical sidebar tail: secondRoot=$secondRoot, visibleRows=$($after.Count), childCenter=$($after[-1].Center), clickY=$point"
                        return $point
                    }
                    continue
                }
            }
        }
        $lastSignature=$null;$stable=0
        Start-Sleep -Milliseconds 250
    }while([DateTime]::UtcNow -lt $deadline)
    throw 'Actual sidebar tail did not settle at a visible click point.'
}
function Wait-Expansion([string]$phase,[bool]$expanded){
    $until=[DateTime]::UtcNow.AddSeconds(16)
    do{
        $drive=Wait-DriveBand
        $r=[SidebarFillProbe]::Client($hwnd)
        $clientHeight=$r.Bottom-$r.Top
        $children=@(Get-ChildBands $drive.Bottom)
        if(($expanded -and $children.Count -gt 0) -or (-not $expanded -and $children.Count -eq 0)){
            # Allow asynchronous tree enumeration and scroll geometry to settle.
            Start-Sleep -Milliseconds 850
            $children=@(Get-ChildBands $drive.Bottom)
            if(($expanded -and $children.Count -gt 0) -or (-not $expanded -and $children.Count -eq 0)){
                $gap=if($children.Count){[int]($clientHeight-22-$children[-1].Bottom)}else{$null}
                $result=[pscustomobject]@{Stage=$phase;ClientHeight=$clientHeight;RootTop=$drive.Top;RootBottom=$drive.Bottom;VisibleChildIconRows=$children.Count;LastChildBottom=if($children.Count){$children[-1].Bottom}else{$null};UnusedBelowLastChildPixels=$gap}
                $proof.Observations.Add($result)
                Save-Shot $phase
                Write-Host ($result | ConvertTo-Json -Compress)
                return $result
            }
        }
        Start-Sleep -Milliseconds 250
    }while([DateTime]::UtcNow -lt $until)
    Save-Shot "failed-$phase"
    throw "Did not observe real tree expansion/collapse during $phase."
}
function Assert-Fill($result) {
    # Twenty actual folders overflow all test sizes. The last visible folder
    # glyph must be within one row + scrollbar/status allowance of the bottom.
    # The old 240px cap leaves a large unused area even with hidden content.
    if($result.VisibleChildIconRows -lt 3 -or $result.UnusedBelowLastChildPixels -gt 65){
        throw "Tree still clips before the available sidebar bottom (observed $($result.VisibleChildIconRows) folder glyph rows and $($result.UnusedBelowLastChildPixels) unused pixels)."
    }
}
try {
    Map-Fixture 'Y:' $shareY $fixtureY.FullName
    Map-Fixture 'Z:' $shareZ $fixtureZ.FullName
    if(-not (Test-Path 'Y:\BDLayout-19\ChildProof-19.txt') -or -not (Test-Path 'Z:\ProofOnZ.txt')){throw 'Mapped paths did not reach their synthetic fixture roots.'}
    $env:BD_LAYOUT_PROFILE=$profile
    $seed=@'
import os,sqlite3,json
from pathlib import Path
p=Path(os.environ["BD_LAYOUT_PROFILE"])
p.parent.mkdir(parents=True,exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute("CREATE TABLE user_preferences (key TEXT PRIMARY KEY,value TEXT)")
    db.executemany("INSERT INTO user_preferences VALUES (?,?)", [
        ("language","en"),("theme_mode","dark"),("view_mode","list"),
        ("sidebar_left_width","300"),("sidebar_drives_height","240"),
        ("sidebar_unified_scroll","false"),("show_quick_access","false"),
        ("interface_scale","1"),("show_preview_panel","false"),("hover_preview","false"),
        ("dual_panel_enabled","false"),("minimize_to_tray","false"),
        ("window_is_maximized","true"),
    ])
    def cols(names):
        return {"columns":[{"id":name,"visible":True,"width":230.0 if name=="Name" else 100.0} for name in names]}
    layout={"files":cols(["Name","Date","Type","Size"]),"computer":cols(["Name","TotalSpace","FreeSpace"]),"recycle_bin":cols(["Name","Date","Type","Size"])}
    db.execute("INSERT INTO user_preferences VALUES ('list_columns',?)",(json.dumps(layout),))
'@
    $seedPath=Join-Path $fixture.FullName 'seed-profile.py'
    [IO.File]::WriteAllText($seedPath,$seed,[Text.UTF8Encoding]::new($false))
    & python $seedPath
    if($LASTEXITCODE){throw 'Could not seed the disposable old divider preference.'}
    $app=Start-Process -FilePath $exe -ArgumentList @('--open-folder','"Y:\."') -WorkingDirectory (Split-Path $exe) -PassThru
    for($i=0;$i -lt 45;$i++){
        if($app.HasExited){throw 'Candidate exited at startup.'}
        $hwnd=[SidebarFillProbe]::FindMain([uint32]$app.Id)
        if($hwnd -ne [IntPtr]::Zero){break}
        Start-Sleep -Seconds 1
    }
    if($hwnd -eq [IntPtr]::Zero){throw 'No actual BD Explorer root window.'}
    $null=[SidebarFillProbe]::ShowWindowAsync($hwnd,3)
    Start-Sleep -Seconds 1
    [SidebarFillProbe]::Focus($hwnd)
    [SidebarFillProbe]::Park($hwnd)
    if([SidebarFillProbe]::GetDpiForWindow($hwnd) -ne 96){throw 'Expected native 96-DPI fixture geometry.'}
    # A visible actual directory in the main list independently verifies the
    # selected blue sidebar row corresponds to the synthetic Y remote drive.
    $null=Wait-File 'BDLayout-00'
    $drive=Wait-DriveBand
    if(@(Get-ChildBands $drive.Bottom).Count -gt 0){
        [SidebarFillProbe]::Click($hwnd,8,[int]$drive.Center)
    }
    $null=Wait-Expansion '01-collapsed-two-remote-roots' $false
    $proof.Collapsed=$true
    $drive=Wait-DriveBand
    if(-not $ExpectClippedBaseline){Assert-ListAndHover ([int]$drive.Center)}
    [SidebarFillProbe]::Click($hwnd,8,[int]$drive.Center)
    $first=Wait-Expansion '02-expanded-tall' $true
    if($ExpectClippedBaseline){
        if($first.UnusedBelowLastChildPixels -lt 100){throw 'Old clipping symptom not reproduced on the exact baseline.'}
        $proof.BaselineClipping=$true
        Write-Host 'Baseline clipping reproduced with old divider preference and real remote tree.'
        return
    }
    Assert-Fill $first
    $proof.Expanded=$true
    # Same visible real arrow collapse/reopen.
    $drive=Wait-DriveBand
    [SidebarFillProbe]::Click($hwnd,8,[int]$drive.Center)
    $null=Wait-Expansion '03-collapse' $false
    $drive=Wait-DriveBand
    [SidebarFillProbe]::Click($hwnd,8,[int]$drive.Center)
    Assert-Fill (Wait-Expansion '04-reexpanded' $true)
    # Resize the real HWND to two smaller client sizes, then maximize again.
    foreach($height in @(550,620)){
        [SidebarFillProbe]::Resize($hwnd,$height)
        [SidebarFillProbe]::Park($hwnd)
        $result=Wait-Expansion "05-resized-$height" $true
        if([Math]::Abs($height-$result.ClientHeight) -gt 20){throw 'Requested native window resize did not settle.'}
        Assert-Fill $result
    }
    $null=[SidebarFillProbe]::ShowWindowAsync($hwnd,3)
    Start-Sleep -Seconds 1
    [SidebarFillProbe]::Focus($hwnd)
    [SidebarFillProbe]::Park($hwnd)
    Assert-Fill (Wait-Expansion '06-maximized-again' $true)
    # The actual sidebar wheel must expose the entire remote tree, not just
    # the first fitted rows. Scroll to bottom and navigate to its last child.
    $r=[SidebarFillProbe]::Client($hwnd)
    $clientHeight=$r.Bottom-$r.Top
    for($i=0;$i -lt 14;$i++){
        [SidebarFillProbe]::Wheel($hwnd,180,[int]($clientHeight-85),-120)
    }
    [SidebarFillProbe]::Park($hwnd)
    Start-Sleep -Milliseconds 1250
    Save-Shot '07-scrolled-bottom'
    $children=@(Get-ChildBands 130)
    if($children.Count -lt 3){throw 'Could not observe real scrolled folder icon rows.'}
    $childY=Wait-StableTailPoint $false
    Save-Shot '07-stable-hover-before-last-child'
    [SidebarFillProbe]::AssertPointer($hwnd,100,$childY)
    [SidebarFillProbe]::Click($hwnd,100,$childY)
    $null=Wait-File 'ChildProof-19.txt'
    $proof.LastChildNavigation=$true
    Save-Shot '08-real-last-child-navigation'
    # The collapsed second remote drive follows the last child. Verify the
    # physical row click by the unique actual file in the second share.
    $children=@(Get-ChildBands 130)
    if($children.Count -lt 1){throw 'Expected the last child still visible.'}
    $zY=Wait-StableTailPoint $true
    Save-Shot '08-stable-hover-before-second-drive'
    [SidebarFillProbe]::AssertPointer($hwnd,100,$zY)
    [SidebarFillProbe]::Click($hwnd,100,$zY)
    $null=Wait-File 'ProofOnZ.txt'
    $proof.SecondDriveNavigation=$true
    Save-Shot '09-real-second-drive-navigation'
    Write-Host 'PASS actual DRIVE_REMOTE fixture, expand/collapse, all remaining height at three native sizes, real scroll to final child and second drive.'
} catch {
    $proof.Error=$_.Exception.Message
    if($hwnd -ne [IntPtr]::Zero -and [SidebarFillProbe]::GetForegroundWindow() -eq $hwnd){
        try{Save-Shot 'failed-final'}catch{}
    }
    throw
} finally {
    if($app -and -not $app.HasExited){
        Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue
    }
    foreach($letter in @('Y:','Z:')){
        if($mappings.Contains($letter)){
            $actual=Get-SmbMapping -LocalPath $letter -ErrorAction SilentlyContinue
            if($actual -and $actual.RemotePath -ieq $mappings[$letter]){
                $null=& net.exe use $letter /delete /y
                $proof.Cleanup[$letter]=($LASTEXITCODE -eq 0)
            }else{$proof.Cleanup[$letter]='mapping did not match fixture; preserved'}
        }
    }
    foreach($share in $shares){
        $actual=Get-SmbShare -Name $share -ErrorAction SilentlyContinue
        if($actual -and $actual.Path.StartsWith($fixture.FullName,[StringComparison]::OrdinalIgnoreCase)){
            Remove-SmbShare -Name $share -Force -Confirm:$false
        }
    }
    $proof | ConvertTo-Json -Depth 8 | Set-Content -Encoding UTF8 -LiteralPath (Join-Path $out.FullName 'sidebar-network-fill.json')
}
