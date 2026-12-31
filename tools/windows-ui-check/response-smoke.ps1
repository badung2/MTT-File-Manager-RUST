# Artifact-only, real-input/desktop-pixel latency smoke test. Run in a fresh
# disposable Windows desktop job; never on a user's live desktop.
param(
    [Parameter(Mandatory=$true)][string]$Candidate,
    [ValidateRange(1,12)][int]$Trials=5,
    [ValidateRange(0,600)][int]$SearchMiB=300,
    [switch]$VerifyWheelDistance,
    [string]$OutputDirectory=(Join-Path $env:GITHUB_WORKSPACE 'response-proof')
)
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP) { throw 'Disposable GitHub Actions desktop only.' }
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') { throw 'Run with pwsh -STA -File.' }
Add-Type -AssemblyName @('UIAutomationClient','UIAutomationTypes','System.Drawing','System.Windows.Forms')
Add-Type @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
public static class MttResponseProbe {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left,Top,Right,Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct Point { public int X,Y; }
    [StructLayout(LayoutKind.Sequential)] private struct BitmapInfo {
        public uint Size; public int Width,Height; public ushort Planes,BitCount;
        public uint Compression,SizeImage; public int XPels,YPels;
        public uint ColorsUsed,ColorsImportant,Padding;
    }
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd,out Rect rect);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hwnd,int command);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr hwnd,IntPtr dc);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hwnd,IntPtr after,int x,int y,int w,int h,uint flags);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(Point p);
    [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr hwnd,uint flags);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags,uint dx,uint dy,int data,UIntPtr extra);
    [DllImport("user32.dll")] private static extern void keybd_event(byte vk,byte scan,uint flags,UIntPtr extra);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumCallback callback,IntPtr data);
    private delegate bool EnumCallback(IntPtr hwnd,IntPtr data);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] private static extern int GetWindowText(IntPtr hwnd,StringBuilder text,int size);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateDIBSection(IntPtr dc,ref BitmapInfo info,uint mode,out IntPtr pixels,IntPtr section,uint offset);
    [DllImport("gdi32.dll")] private static extern IntPtr SelectObject(IntPtr dc,IntPtr obj);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr obj);
    [DllImport("gdi32.dll")] private static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32.dll")] private static extern bool BitBlt(IntPtr dst,int x,int y,int w,int h,IntPtr src,int sx,int sy,uint op);
    public static string Title(IntPtr hwnd) { var b=new StringBuilder(512); GetWindowText(hwnd,b,b.Capacity); return b.ToString(); }
    public static IntPtr MttWindow(uint pid) {
        IntPtr result=IntPtr.Zero;
        EnumWindows((h,d)=>{uint p; GetWindowThreadProcessId(h,out p);
          if(p!=pid || !IsWindowVisible(h) || !(Title(h).Contains("BD Explorer") || Title(h).Contains("MTT File Manager"))) return true;
          result=h; return false;},IntPtr.Zero);
        return result;
    }
    public static bool OwnPoint(IntPtr hwnd,int x,int y) { return GetAncestor(WindowFromPoint(new Point{X=x,Y=y}),2)==hwnd; }
    public static bool FocusByClick(IntPtr hwnd,int x,int y) {
        if(!IsWindowVisible(hwnd)) return false;
        SetWindowPos(hwnd,new IntPtr(-1),0,0,0,0,0x0013);
        Thread.Sleep(250);
        SetForegroundWindow(hwnd);
        if(GetForegroundWindow()!=hwnd && OwnPoint(hwnd,x,y)) {
            SetCursorPos(x,y); mouse_event(2,0,0,0,UIntPtr.Zero); mouse_event(4,0,0,0,UIntPtr.Zero);
            Thread.Sleep(100);
        }
        return GetForegroundWindow()==hwnd;
    }
    public static void ClearTopMost(IntPtr hwnd) { SetWindowPos(hwnd,new IntPtr(-2),0,0,0,0,0x0013); }
    private static void CheckPoint(IntPtr hwnd,int x,int y) {
        if(GetForegroundWindow()!=hwnd || !OwnPoint(hwnd,x,y)) throw new InvalidOperationException("Input point is not owned by the foreground test window");
    }
    [DllImport("user32.dll",EntryPoint="SystemParametersInfoW",SetLastError=true)] private static extern bool GetSystemParameters(uint action,uint parameter,out uint value,uint flags);
    [DllImport("user32.dll",EntryPoint="SystemParametersInfoW",SetLastError=true)] private static extern bool SetSystemParameters(uint action,uint parameter,IntPtr value,uint flags);
    public static uint WheelLines() {
        uint count; if(!GetSystemParameters(0x0068,0,out count,0)) throw new System.ComponentModel.Win32Exception();
        return count;
    }
    public static void WheelLines(uint count) {
        // SPI_SETWHEELSCROLLLINES and SPIF_SENDCHANGE, no profile/registry persist.
        if(!SetSystemParameters(0x0069,count,IntPtr.Zero,2) || WheelLines()!=count) throw new System.ComponentModel.Win32Exception();
    }
    public static void Wheel(IntPtr hwnd,int x,int y,int amount) {
        Move(hwnd,x,y); CheckPoint(hwnd,x,y);
        if(GetAsyncKeyState(1)<0 || GetAsyncKeyState(0x10)<0 || GetAsyncKeyState(0x11)<0 || GetAsyncKeyState(0x12)<0) throw new InvalidOperationException("Unexpected modifier or button held");
        mouse_event(0x0800,0,0,amount,UIntPtr.Zero);
    }
    public static void Move(IntPtr hwnd,int x,int y) { CheckPoint(hwnd,x,y); if(!SetCursorPos(x,y)) throw new InvalidOperationException("Cursor move failed"); }
    public static void Click(IntPtr hwnd,int x,int y) { Move(hwnd,x,y); Thread.Sleep(100); CheckPoint(hwnd,x,y); mouse_event(2,0,0,0,UIntPtr.Zero); Thread.Sleep(50); mouse_event(4,0,0,0,UIntPtr.Zero); }
    private sealed class ScreenRegion : IDisposable {
        private IntPtr screen,dc,bitmap,old,pixels;
        public int X,Y,W,H;
        public ScreenRegion(int x,int y,int w,int h) {
            X=x;Y=y;W=w;H=h;
            var info=new BitmapInfo{Size=40,Width=w,Height=-h,Planes=1,BitCount=32};
            screen=GetDC(IntPtr.Zero); dc=CreateCompatibleDC(screen);
            bitmap=CreateDIBSection(screen,ref info,0,out pixels,IntPtr.Zero,0);
            if(screen==IntPtr.Zero||dc==IntPtr.Zero||bitmap==IntPtr.Zero||pixels==IntPtr.Zero) { Dispose(); throw new InvalidOperationException("Desktop capture setup failed"); }
            old=SelectObject(dc,bitmap);
        }
        public byte[] Capture() {
            if(!BitBlt(dc,0,0,W,H,screen,X,Y,0x40CC0020u)) throw new InvalidOperationException("Desktop BitBlt failed");
            var b=new byte[W*H*4]; Marshal.Copy(pixels,b,0,b.Length); return b;
        }
        public void Dispose() {
            if(old!=IntPtr.Zero) SelectObject(dc,old);
            if(bitmap!=IntPtr.Zero) DeleteObject(bitmap);
            if(dc!=IntPtr.Zero) DeleteDC(dc);
            if(screen!=IntPtr.Zero) ReleaseDC(IntPtr.Zero,screen);
        }
    }
    private static int Changed(byte[] before,byte[] after,bool blue) {
        int count=0;
        for(int i=0;i<before.Length;i+=4) {
            int db=after[i]-before[i], dg=after[i+1]-before[i+1], dr=after[i+2]-before[i+2];
            if(blue ? (db-dr>=10 && db-dg>=3 && Math.Abs(dr)+Math.Abs(dg)+Math.Abs(db)>=14) : (Math.Abs(db)+Math.Abs(dg)+Math.Abs(dr)>=60)) count++;
        }
        return count;
    }
    public static bool IsBlankLight(IntPtr hwnd,int x,int y,int w,int h) {
        CheckPoint(hwnd,x,y); CheckPoint(hwnd,x+w-1,y+h-1);
        using(var c=new ScreenRegion(x,y,w,h)) {
            var b=c.Capture(); int light=0;
            for(int i=0;i<b.Length;i+=4) if(b[i]>=225 && b[i+1]>=225 && b[i+2]>=225 && Math.Abs(b[i+2]-b[i])<16) light++;
            return light >= (w*h*97)/100;
        }
    }
    private static void WriteBmp(string path,byte[] pixels,int w,int h) {
        using(var stream=File.Create(path)) using(var writer=new BinaryWriter(stream)) {
            writer.Write((ushort)0x4d42); writer.Write(54+pixels.Length); writer.Write(0); writer.Write(54);
            writer.Write(40); writer.Write(w); writer.Write(-h); writer.Write((ushort)1); writer.Write((ushort)32);
            writer.Write(0); writer.Write(pixels.Length); writer.Write(0); writer.Write(0); writer.Write(0); writer.Write(0);
            writer.Write(pixels);
        }
    }
    public sealed class Sample { public double BeginMs,EndMs; public int ChangedPixels; }
    public sealed class Measurement {
        public string Kind,Status,ResetMode;
        public int InputX,InputY,DestinationX,DestinationY,RegionX,RegionY,RegionWidth,RegionHeight,Threshold,BaselineChangedPixels,WheelDelta;
        public double InputCallMs,LowerBoundMs,UpperBoundMs,RestoreChangedPixels;
        public List<Sample> Samples=new List<Sample>();
    }
    public static Measurement Measure(IntPtr hwnd,string kind,int x,int y,int endX,int endY,int sx,int sy,int w,int h,int wheelDelta,string evidencePrefix,bool cancelDrag) {
        bool drag=kind=="marquee" || kind=="marquee-update";
        bool update=kind=="marquee-update";
        var m=new Measurement{Kind=kind,Status="timeout",ResetMode=drag?(cancelDrag?"escape+release":"release"):"reverse-wheel",InputX=x,InputY=y,DestinationX=endX,DestinationY=endY,RegionX=sx,RegionY=sy,RegionWidth=w,RegionHeight=h,WheelDelta=wheelDelta,Threshold=drag?Math.Max(28,w*h/8):Math.Max(120,w*h/500)};
        CheckPoint(hwnd,x,y); CheckPoint(hwnd,sx,sy); CheckPoint(hwnd,sx+w-1,sy+h-1);
        if(GetAsyncKeyState(1)<0 || GetAsyncKeyState(0x10)<0 || GetAsyncKeyState(0x11)<0 || GetAsyncKeyState(0x12)<0) throw new InvalidOperationException("Mouse or modifier already held");
        Move(hwnd,x,y); Thread.Sleep(75);
        bool pressed=false;
        try {
            if(drag) { mouse_event(2,0,0,0,UIntPtr.Zero); pressed=true; Thread.Sleep(65); }
            if(update) { Move(hwnd,endX-48,endY-48); Thread.Sleep(120); }
            using(var c=new ScreenRegion(sx,sy,w,h)) {
                var before=c.Capture(); Thread.Sleep(35);
                var second=c.Capture(); m.BaselineChangedPixels=Changed(before,second,drag);
                if(m.BaselineChangedPixels>=m.Threshold) { m.Status="unstable-before-input"; return m; }
                before=second;
                CheckPoint(hwnd,x,y);
                if(drag) CheckPoint(hwnd,endX,endY);
                var sw=Stopwatch.StartNew(); // before the actual Windows input event, not after a PowerShell sleep
                if(drag) { if(!SetCursorPos(endX,endY)) throw new InvalidOperationException("Drag move failed"); }
                else mouse_event(0x0800,0,0,wheelDelta,UIntPtr.Zero);
                m.InputCallMs=sw.Elapsed.TotalMilliseconds;
                double lower=0;
                while(sw.ElapsedMilliseconds<1250) {
                    if(GetForegroundWindow()!=hwnd) throw new InvalidOperationException("Foreground changed during sample");
                    double begin=sw.Elapsed.TotalMilliseconds;
                    var frame=c.Capture(); double end=sw.Elapsed.TotalMilliseconds;
                    int changed=Changed(before,frame,drag);
                    m.Samples.Add(new Sample{BeginMs=begin,EndMs=end,ChangedPixels=changed});
                    if(changed>=m.Threshold) {
                        m.Status="observed";m.LowerBoundMs=lower;m.UpperBoundMs=end;
                        // Save the exact measured baseline and first positive pixels,
                        // after recording the timestamp; disk I/O is not timed.
                        WriteBmp(evidencePrefix+"-baseline.bmp",before,w,h);
                        WriteBmp(evidencePrefix+"-first-positive.bmp",frame,w,h);
                        break;
                    }
                    lower=begin; Thread.Sleep(8);
                }
                if(drag) {
                    // In the idle case explicitly cancel before releasing, so test
                    // repetitions do not leave selected rows under the next ROI.
                    // During search do not send Escape: it can leave the search view.
                    if(cancelDrag && GetForegroundWindow()==hwnd) {
                        keybd_event(0x1b,0,0,UIntPtr.Zero);
                        keybd_event(0x1b,0,2,UIntPtr.Zero);
                    }
                    mouse_event(4,0,0,0,UIntPtr.Zero); pressed=false; Thread.Sleep(200);
                    m.RestoreChangedPixels=Changed(before,c.Capture(),true);
                } else {
                    // Return to the original wheel position; restoration is logged,
                    // not assumed to be pixel-perfect on a scrolling search result.
                    if(GetForegroundWindow()!=hwnd) throw new InvalidOperationException("Wheel reset target lost focus");
                    Thread.Sleep(170); mouse_event(0x0800,0,0,-wheelDelta,UIntPtr.Zero); Thread.Sleep(220);
                    m.RestoreChangedPixels=Changed(before,c.Capture(),false);
                }
            }
        } finally { if(pressed) mouse_event(4,0,0,0,UIntPtr.Zero); }
        return m;
    }
}
'@
$null=[MttResponseProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
$out=New-Item -ItemType Directory -Path $OutputDirectory -Force
if($VerifyWheelDistance){$SearchMiB=0}
$fixture=New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ('MTT-Response-'+[Guid]::NewGuid().ToString('N')))
$dragPath=Join-Path $fixture.FullName 'Drag'
$wheelPath=Join-Path $fixture.FullName 'Wheel'
$searchPath=Join-Path $fixture.FullName 'Search'
$null=New-Item -ItemType Directory -Path $dragPath,$wheelPath,$searchPath
# Dense rows are needed in the marquee fixture too: MTT's selection anchor
# historically clamps to real content height rather than extending into space
# below a very short listing. Use blank space to the right of actual columns.
for($i=0;$i -lt 240;$i++){
    foreach($d in @($dragPath,$wheelPath)){[IO.File]::WriteAllText((Join-Path $d ('Item-{0:D4}.txt'-f $i)),'synthetic file')}
}
if($SearchMiB -gt 0){
    for($i=0;$i -lt 240;$i++){ [IO.File]::WriteAllText((Join-Path $searchPath ('Item-{0:D4}.txt'-f $i)),'MTTLATENCYPULSE') }
    # Root matches arrive first, while nested nonmatches are scanned. Bound the
    # total bytes and leave them as ordinary text; no loops on a live disk tree.
    $payload=[Text.Encoding]::ASCII.GetBytes(('ordinary nonmatching text ' * 10923).Substring(0,262144))
    for($i=0;$i -lt $SearchMiB*4;$i++) {
        $d=Join-Path $searchPath ('Miss-{0:D2}' -f [Math]::Floor($i/100))
        if($i % 100 -eq 0){$null=New-Item -ItemType Directory -Path $d -Force}
        [IO.File]::WriteAllBytes((Join-Path $d ('Nonmatch-{0:D4}.txt'-f $i)),$payload)
    }
}
$rootApp=@(Get-ChildItem -LiteralPath $Candidate -Recurse -Filter 'mtt-file-manager.exe' -File)
if($rootApp.Count -ne 1){ throw 'Expected exactly one candidate executable.' }
$exe=$rootApp[0].FullName
$state=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager\state\app_state.db'
if(Test-Path $state){ throw 'Expected blank profile. Run this benchmark in its own fresh artifact-only job.' }
$env:MTT_RESPONSE_STATE=$state
$seed=@'
import json, os, sqlite3
from pathlib import Path
p=Path(os.environ['MTT_RESPONSE_STATE']); p.parent.mkdir(parents=True,exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute('CREATE TABLE user_preferences(key TEXT PRIMARY KEY,value TEXT)')
    db.executemany('INSERT INTO user_preferences VALUES (?,?)',[
      ('language','en'),('theme_mode','light'),('view_mode','list'),('interface_scale','1'),
      ('list_stripes_enabled','false'),('show_preview_panel','false'),('hover_preview','false'),
      ('dual_panel_enabled','false'),('minimize_to_tray','false'),('window_is_maximized','false'),('startup_location','computer'),
      ('window_width','1100'),('window_height','700'),('scroll_interpolation','true')])
    def cols(names):
        return {'columns':[{'id':name,'visible':True,'width':210.0 if name=='Name' else 90.0} for name in names]}
    db.execute('INSERT INTO user_preferences VALUES (?,?)',('list_columns',json.dumps({'files':cols(['Name','Date','Type','Size']),'computer':cols(['Name','TotalSpace','FreeSpace']),'recycle_bin':cols(['Name','Date','Type','Size'])})))
'@
$seed | python '-'
if($LASTEXITCODE){ throw 'Could not seed isolated MTT profile' }
$shell=New-Object -ComObject Shell.Application
$ws=New-Object -ComObject WScript.Shell
$rows=[Collections.Generic.List[object]]::new()
$errors=[Collections.Generic.List[string]]::new()
function Bounds([IntPtr]$h) {
    $r=New-Object MttResponseProbe+Rect
    if(-not [MttResponseProbe]::GetWindowRect($h,[ref]$r)){throw 'Window bounds unavailable'}
    return [Drawing.Rectangle]::Intersect([Windows.Forms.Screen]::FromHandle($h).WorkingArea,[Drawing.Rectangle]::FromLTRB($r.Left,$r.Top,$r.Right,$r.Bottom))
}
function Elements([IntPtr]$h){return [Windows.Automation.AutomationElement]::FromHandle($h).FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition)}
function Find-Name([IntPtr]$h,[string]$label){
    $root=[Windows.Automation.AutomationElement]::FromHandle($h)
    $c=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$label)
    $e=$root.FindFirst([Windows.Automation.TreeScope]::Descendants,$c)
    if($e -and -not $e.Current.IsOffscreen){return $e}
}
function Wait-Name([IntPtr]$h,[string]$label,[int]$seconds=20){
    $deadline=[DateTime]::UtcNow.AddSeconds($seconds)
    do {$e=Find-Name $h $label;if($e){return $e};Start-Sleep -Milliseconds 100}while([DateTime]::UtcNow -lt $deadline)
    throw "Expected visible element '$label'"
}
function Wait-Focus([IntPtr]$h) {
    # Startup restores its own persisted geometry. Require the stable shared
    # working area rather than an early, temporarily restored window rectangle.
    for($attempt=0;$attempt -lt 12;$attempt++) {
        $null=[MttResponseProbe]::ShowWindowAsync($h,3)
        Start-Sleep -Milliseconds 500
        $r=Bounds $h;$screen=[Windows.Forms.Screen]::FromHandle($h).WorkingArea
        if($r.Width -ge $screen.Width-12 -and $r.Height -ge $screen.Height-12){
            Start-Sleep -Milliseconds 250;$r2=Bounds $h
            if($r -eq $r2){break}
        }
    }
    if($r.Width -lt $screen.Width-12 -or $r.Height -lt $screen.Height-12){throw "Could not maximize to equivalent working area: $r / $screen"}
    if(-not [MttResponseProbe]::FocusByClick($h,($r.Left+[int]($r.Width*.77)),($r.Top+[int]($r.Height*.78)))) {throw 'Verified target could not be focused'}
    Start-Sleep -Milliseconds 350
}
function Send-Keys([IntPtr]$h,[string]$keys){
    if([MttResponseProbe]::GetForegroundWindow() -ne $h){throw 'Target lost focus; no keys sent'}
    [Windows.Forms.SendKeys]::SendWait($keys)
}
function Click-Element([IntPtr]$h,$e){
    $b=$e.Current.BoundingRectangle
    if($b.IsEmpty -or $e.Current.IsOffscreen){throw 'Empty element bounds'}
    [MttResponseProbe]::Click($h,[int]($b.Left+$b.Width/2),[int]($b.Top+$b.Height/2))
}
function Shot([IntPtr]$h,[string]$name) {
    if([MttResponseProbe]::GetForegroundWindow() -ne $h){return}
    $r=Bounds $h; $img=[Drawing.Bitmap]::new($r.Width,$r.Height); $g=[Drawing.Graphics]::FromImage($img)
    try{$g.CopyFromScreen($r.Left,$r.Top,0,0,$r.Size);$img.Save((Join-Path $out.FullName ($name+'.png')),[Drawing.Imaging.ImageFormat]::Png)}finally{$g.Dispose();$img.Dispose()}
}
function Open-Mtt([string]$path){
    $p=Start-Process -FilePath $exe -ArgumentList @('--open-folder',('"{0}"'-f $path)) -WorkingDirectory (Split-Path $exe) -PassThru
    try{
        for($i=0;$i -lt 50;$i++){
            $p.Refresh();if($p.HasExited){throw "Candidate exited: $($p.ExitCode)"}
            $h=[MttResponseProbe]::MttWindow([uint32]$p.Id)
            if($h -ne [IntPtr]::Zero){Wait-Focus $h;return @{Handle=$h;Process=$p}}
            Start-Sleep -Milliseconds 500
        }
        throw 'No candidate window'
    }catch{if(-not $p.HasExited){$null=$p.CloseMainWindow()};throw}
}
function Close-Mtt($instance){
    if($instance){[MttResponseProbe]::ClearTopMost($instance.Handle);$p=$instance.Process;if(-not $p.HasExited){$null=$p.CloseMainWindow();if(-not $p.WaitForExit(8000)){Stop-Process -Id $p.Id -Force;$p.WaitForExit()}}}
}
function Open-Explorer([string]$path){
    $null=Start-Process explorer.exe -ArgumentList ('/n,"{0}"'-f $path)
    $deadline=[DateTime]::UtcNow.AddSeconds(25)
    do {
        foreach($w in $shell.Windows()){
            try {
                if($w.Document.Folder.Self.Path -ne $path){continue}
                $h=[IntPtr]([long]$w.HWND)
                if(-not [MttResponseProbe]::IsWindowVisible($h)){continue}
                $w.Document.CurrentViewMode=4   # FVM_DETAILS, identical logical view category to MTT
                Wait-Focus $h
                return @{Handle=$h;Window=$w}
            }catch{Write-Host ("Waiting for Explorer details view: "+$_.Exception.Message)}
        }
        Start-Sleep -Milliseconds 250
    }while([DateTime]::UtcNow -lt $deadline)
    throw 'No verified native Explorer for synthetic fixture'
}
function Mtt-Search([IntPtr]$h){
    $doc=Find-Name $h 'File names or text contents (includes subfolders; text files up to 8 MiB). Click to search names.'
    if(-not $doc){
        $mode=Wait-Name $h 'Name search (includes subfolders). Click to search text contents.'
        Click-Element $h $mode
        $doc=Wait-Name $h 'File names or text contents (includes subfolders; text files up to 8 MiB). Click to search names.'
    }
    $b=$doc.Current.BoundingRectangle
    [MttResponseProbe]::Click($h,[int]($b.Left-90),[int]($b.Top+$b.Height/2))
    Send-Keys $h '^a'; Start-Sleep -Milliseconds 100
    [Windows.Forms.Clipboard]::SetText('MTTLATENCYPULSE'); Send-Keys $h '^v'
    Start-Sleep -Milliseconds 150
    Send-Keys $h '{ENTER}'
}
function Explorer-Search([IntPtr]$h){
    Send-Keys $h '^e';Start-Sleep -Milliseconds 200
    [Windows.Forms.Clipboard]::SetText('content:MTTLATENCYPULSE'); Send-Keys $h '^v';Send-Keys $h '{ENTER}'
}
function Progress([IntPtr]$h,[string]$app){
    if($app -eq 'MTT'){
        foreach($e in (Elements $h)){ if(-not $e.Current.IsOffscreen -and $e.Current.Name -like 'Searching*files checked*'){return $e.Current.Name} }
    } else {
        # Native Explorer exposes 'Searching...' or 'Working on it...' on
        # different Windows builds. No active proof means no concurrent claim.
        foreach($e in (Elements $h)){if(-not $e.Current.IsOffscreen -and $e.Current.Name -match '^(Searching[. …]*|Working on it[. …]*)$'){return $e.Current.Name}}
    }
    return $null
}
function Record($app,$phase,$trial,$m,$before,$after,$dpi){
    $status=$m.Status
    # A change that does not reverse after returning the wheel or releasing
    # the marquee in a blank ROI can also be unrelated background activity.
    if($status -eq 'observed' -and $m.ResetMode -ne 'release' -and $m.RestoreChangedPixels -ge $m.Threshold){$status='inconclusive-reset-difference'}
    if($phase -eq 'content-search' -and (-not $before -or -not $after)){$status='inconclusive-search-not-confirmed'}
    $o=[pscustomobject]@{App=$app;Phase=$phase;Trial=$trial;Status=$status;Dpi=$dpi;SearchBefore=$before;SearchAfter=$after;Measurement=$m}
    $rows.Add($o)
    Write-Host ("{0} {1} {2} {3}: {4}; interval {5:F1}-{6:F1} ms" -f $app,$phase,$m.Kind,$trial,$status,$m.LowerBoundMs,$m.UpperBoundMs)
}
function Measure-Case([IntPtr]$h,[string]$app,[string]$phase,[string[]]$kinds,[int]$count){
    $dpi=[MttResponseProbe]::GetDpiForWindow($h)
    if($dpi -ne 96){throw "Expected shared 96 DPI, got $dpi"}
    $r=Bounds $h
    # Anchor the wheel capture on the actual first file's accessible row when
    # exposed. Capture only name-column pixels, not progress/footer controls.
    $first=Find-Name $h 'Item-0000.txt';if(-not $first){$first=Find-Name $h 'Item-0000'}
    if(-not $first){throw 'First synthetic filename not visible; no meaningful measurement'}
    $b=$first.Current.BoundingRectangle
    $wheelX=[int]($b.Left+8);$wheelY=[int]($b.Top+2)
    if($wheelX+190 -gt $r.Right -or $wheelY+190 -gt $r.Bottom-48){throw "Unexpected row capture bounds: $b"}
    $cursorX=[int]($r.Left+$r.Width*.78);$cursorY=[int]($r.Top+$r.Height*.55)
    # Find a verified blank rectangle away from row labels and scrollbars.
    $drag=$null
    if($kinds -contains 'marquee' -or $kinds -contains 'marquee-update'){
        foreach($dy in @(.49,.58,.68,.37)){
            foreach($dx in @(.70,.59,.45)){
                $x=[int]($r.Left+$r.Width*$dx);$y=[int]($r.Top+$r.Height*$dy)
                if($x+140 -ge $r.Right-36 -or $y+108 -ge $r.Bottom-38){continue}
                if([MttResponseProbe]::IsBlankLight($h,$x+4,$y+4,132,100)){$drag=@($x,$y);break}
            }
            if($drag){break}
        }
        if(-not $drag){$errors.Add("$app $phase marquee: no verified blank interior; inconclusive")}
    }
    Shot $h ("$app-$phase-$($kinds[0])-before")
    for($i=0;$i -lt $count;$i++){
        foreach($kind in $kinds){
            $before=$null;$after=$null
            if($phase -eq 'content-search'){$before=Progress $h $app;if(-not $before){$errors.Add("$app content-search ended before $kind trial $i");continue}}
            try {
                $evidence=Join-Path $out.FullName ("$app-$phase-$kind-$i")
                if($kind -eq 'wheel'){
                    $m=[MttResponseProbe]::Measure($h,'wheel',$cursorX,$cursorY,0,0,$wheelX,$wheelY,186,190,-120,$evidence,$false)
                }elseif($drag){
                    $x=[int]$drag[0];$y=[int]$drag[1]
                    # A small interior near the final endpoint is blank before the
                    # move, including when extending a pre-existing marquee.
                    $m=[MttResponseProbe]::Measure($h,$kind,$x,$y,($x+140),($y+108),($x+100),($y+70),30,24,0,$evidence,($phase -ne 'content-search'))
                }else{continue}
                if($phase -eq 'content-search'){$after=Progress $h $app}
                Record $app $phase $i $m $before $after $dpi
            }catch{$errors.Add("$app $phase $kind trial ${i}: "+$_.Exception.Message)}
        }
    }
    Shot $h ("$app-$phase-$($kinds[0])-after")
}
# Verify settled distance, not first changed pixels or latency. Both active
# apps receive the same real notch on the same synthetic Details-view listing.
# Touch/drag timing remains the independent response proof above.
function Read-FileRows([IntPtr]$h) {
    foreach($e in (Elements $h)){
        try{
            $name=$e.Current.Name;$b=$e.Current.BoundingRectangle
            if(-not $e.Current.IsOffscreen -and $name -match '^Item-(\d{4})(?:\.txt)?$' -and -not $b.IsEmpty -and $b.Height -gt 0 -and $b.Width -gt 0){
                [pscustomobject]@{Index=[int]$Matches[1];Name=$name;Top=$b.Top;Bottom=$b.Bottom;Left=$b.Left;Width=$b.Width}
            }
        }catch{}
    }
}
function Top-AtAnchor([IntPtr]$h,[double]$y,[double]$stride) {
    $at=@(Read-FileRows $h | Where-Object {[Math]::Abs($_.Top-$y) -le [Math]::Min(2.0,$stride/8)} | Sort-Object Index -Unique)
    if($at.Count -eq 1){return $at[0]}
}
function Wait-SettledRow([IntPtr]$h,[double]$anchor,[double]$stride,[int]$previous,[bool]$expectMotion){
    # Software-rendered CI desktops can present hundreds of milliseconds late.
    # Sample after quiescence and require three consecutive observations.
    Start-Sleep -Milliseconds 1800
    $deadline=[DateTime]::UtcNow.AddSeconds(8);$last=-1;$stable=0
    do {
        if([MttResponseProbe]::GetForegroundWindow() -ne $h){throw 'Wheel window lost verified foreground'}
        $r=Top-AtAnchor $h $anchor $stride
        if($null -ne $r -and (-not $expectMotion -or $r.Index -ne $previous)){
            if($r.Index -eq $last){$stable++}else{$last=$r.Index;$stable=1}
            if($stable -ge 3){return $r.Index}
        }else{$stable=0}
        Start-Sleep -Milliseconds 200
    }while([DateTime]::UtcNow -lt $deadline)
    throw 'No settled filename aligned with the real initial row anchor; inspect screenshots.'
}
# Native Explorer may apply live wheel settings differently and can settle
# at fractional row positions. Measure the same real file's vertical movement
# at the normal 3-line setting, not its ability to align a row after SPI=0.
function Wait-ExplorerDisplacement([IntPtr]$h,[int]$index,[double]$previousTop,[double]$stride){
    Start-Sleep -Milliseconds 1800
    $deadline=[DateTime]::UtcNow.AddSeconds(8);$last=$null;$stable=0
    do {
        if([MttResponseProbe]::GetForegroundWindow() -ne $h){throw 'Explorer lost verified foreground'}
        $current=@(Read-FileRows $h | Where-Object {$_.Index -eq $index} | Sort-Object Top -Unique)
        if($current.Count -eq 1){
            $delta=$previousTop-$current[0].Top
            if([Math]::Abs($delta) -gt 1){
                if($null -ne $last -and [Math]::Abs($delta-$last) -lt 1){$stable++}else{$last=$delta;$stable=1}
                if($stable -ge 3){return [pscustomobject]@{MovedPixels=$delta;MovedRows=$delta/$stride;AnchorFile=$current[0].Name;AfterTop=$current[0].Top}}
            }
        }else{$stable=0}
        Start-Sleep -Milliseconds 200
    }while([DateTime]::UtcNow -lt $deadline)
    throw 'No settled native Explorer displacement on the same visible fixture row.'
}
function Verify-WheelDistance {
    $old=[MttResponseProbe]::WheelLines()
    $proof=[ordered]@{CandidateSHA256=(Get-FileHash -LiteralPath $exe).Hash;OriginalWheelLines=$old;Restored=$false;Cases=[Collections.Generic.List[object]]::new();NativeComparison=$null;Errors=[Collections.Generic.List[string]]::new();Method='Real Win32 mouse_event, native SPI preferences, actual UIA row names/coordinates, saved screenshots. BD Explorer checks six configured cases. Native Explorer compares the normal three-line setting using the same visible file displacement.'}
    try{
        foreach($app in @('MTT','Explorer')){
            $instance=$null
            try{
                if($app -eq 'Explorer'){
                    [MttResponseProbe]::WheelLines([uint32]3)
                    Start-Sleep -Milliseconds 1000
                    if([MttResponseProbe]::WheelLines() -ne 3){throw 'Could not establish normal three-line setting before opening Explorer'}
                }
                $instance=if($app -eq 'MTT'){Open-Mtt $wheelPath}else{Open-Explorer $wheelPath}
                $h=$instance.Handle
                $null=[MttResponseProbe]::ShowWindowAsync($h,3);Start-Sleep -Seconds 2
                Wait-Focus $h
                if([MttResponseProbe]::GetDpiForWindow($h) -ne 96){throw 'Expected common 96 DPI'}
                if($app -eq 'MTT'){$null=Wait-Name $h '240 items'}
                $first=Find-Name $h 'Item-0000.txt';if(-not $first){$first=Wait-Name $h 'Item-0000'}
                $second=Find-Name $h 'Item-0001.txt';if(-not $second){$second=Wait-Name $h 'Item-0001'}
                $anchor=$first.Current.BoundingRectangle.Top
                $stride=$second.Current.BoundingRectangle.Top-$anchor
                $r=Bounds $h
                if($stride -lt 12 -or $stride -gt 80){throw "Unexpected Details row spacing $stride"}
                $visible=@(Read-FileRows $h | Where-Object {$_.Top -ge $anchor-1 -and $_.Bottom -le $r.Bottom-24} | Sort-Object Index -Unique)
                # Real Details viewport may differ from Explorer; one page is
                # its own visible row count, allowing a partial/overlap row.
                if($visible.Count -lt 6){throw 'Could not establish visible row count from actual file geometry'}
                $x=[int]($r.Left+$r.Width*.78);$y=[int]($r.Top+$r.Height*.55)
                [MttResponseProbe]::Move($h,$x,$y);Start-Sleep -Milliseconds 700
                Shot $h "$app-wheel-distance-initial"
                if($app -eq 'Explorer'){
                    # The same interior file remains fully visible after a
                    # normal notch. Use its measured top, not row quantization.
                    $control=@(Read-FileRows $h | Where-Object {$_.Index -eq 8} | Sort-Object Top -Unique)
                    if($control.Count -ne 1){throw 'Expected a unique visible Explorer interior row Item-0008'}
                    Shot $h 'Explorer-three-before'
                    [MttResponseProbe]::Wheel($h,$x,$y,-120)
                    try{$motion=Wait-ExplorerDisplacement $h 8 $control[0].Top $stride}finally{Shot $h 'Explorer-three-after'}
                    $appThree=@($proof.Cases | Where-Object {$_.App -eq 'MTT' -and $_.Case -eq 'three'})
                    if($appThree.Count -ne 1 -or -not $appThree[0].Passed){throw 'No valid BD Explorer 3-line measurement for comparison'}
                    $appRows=[double]$appThree[0].ActualTopIndex
                    $appPixels=$appRows*[double]$appThree[0].RowStride
                    $exact=[Math]::Abs($motion.MovedRows-$appRows) -lt 0.001
                    # A control measurement is evidence, not an assertion that
                    # Explorer snaps to the nominal setting. Preserve the exact
                    # measured difference independently from the strict app checks.
                    $proof.NativeComparison=[ordered]@{Observed=$true;ConfiguredWheelLines=3;ExplorerMeasuredRows=$motion.MovedRows;ExplorerMeasuredPixels=$motion.MovedPixels;ExplorerRowStride=$stride;BDExplorerMeasuredRows=$appRows;BDExplorerComputedPixels=$appPixels;BDExplorerRowStride=$appThree[0].RowStride;DeltaBDMinusExplorerRows=$appRows-$motion.MovedRows;ExactRowsEquivalent=$exact}
                    $proof.Cases.Add([pscustomobject]@{App=$app;Case='three';WheelLines=3;MovedRows=$motion.MovedRows;MovedPixels=$motion.MovedPixels;NominalConfigured=3;RowStride=$stride;AnchorFile=$motion.AnchorFile;BeforeTop=$control[0].Top;AfterTop=$motion.AfterTop;MeasurementVerified=$true;ExactRowsEquivalent=$exact})
                    Write-Host "Native comparison observed: Explorer $($motion.MovedPixels) px / $($motion.MovedRows) rows; BD Explorer $appPixels px / $appRows rows; configured 3; exact row equality=$exact"
                    if(-not $exact){Write-Warning 'Measured native Explorer distance differs from BD Explorer; exact equivalence is not established.'}
                    continue
                }
                foreach($case in @(@{Name='disabled';Lines=[uint32]0;Parts=@(-120);Expected=0}, @{Name='one';Lines=[uint32]1;Parts=@(-120);Expected=1}, @{Name='three';Lines=[uint32]3;Parts=@(-120);Expected=3}, @{Name='five';Lines=[uint32]5;Parts=@(-120);Expected=5}, @{Name='four-quarter-detents';Lines=[uint32]3;Parts=@(-30,-30,-30,-30);Expected=3}, @{Name='page';Lines=[uint32]::MaxValue;Parts=@(-120);Expected=$null})){
                    [MttResponseProbe]::WheelLines($case.Lines);Start-Sleep -Milliseconds 850
                    if([MttResponseProbe]::WheelLines() -ne $case.Lines){throw 'Live wheel setting did not match'}
                    $initial=Top-AtAnchor $h $anchor $stride;if($null -eq $initial -or $initial.Index -ne 0){throw 'Expected Item-0000 at unchanged row anchor before input'}
                    Shot $h "$app-$($case.Name)-before"
                    foreach($part in $case.Parts){[MttResponseProbe]::Wheel($h,$x,$y,$part);Start-Sleep -Milliseconds 90}
                    try{$moved=Wait-SettledRow $h $anchor $stride 0 ($case.Lines -ne 0)}finally{Shot $h "$app-$($case.Name)-after"}
                    $pass=if($case.Name -eq 'page'){[Math]::Abs($moved-$visible.Count) -le 1}else{$moved -eq $case.Expected}
                    $proof.Cases.Add([pscustomobject]@{App=$app;Case=$case.Name;WheelLines=$case.Lines;ActualTopIndex=$moved;Expected=$case.Expected;VisibleFullRows=$visible.Count;RowStride=$stride;AnchorY=$anchor;Passed=$pass})
                    Write-Host "$app $($case.Name): one total detent moved $moved rows (expected $($case.Expected), own page rows $($visible.Count)); passed=$pass"
                    if(-not $pass){$proof.Errors.Add("$app $($case.Name): incorrect row count $moved")}
                    if($case.Lines -ne 0){
                        [MttResponseProbe]::Wheel($h,$x,$y,120)
                        $reset=Wait-SettledRow $h $anchor $stride $moved $true
                        if($reset -ne 0){throw "Reverse wheel did not restore the actual first row: $reset"}
                    }
                    Shot $h "$app-$($case.Name)-restored"
                }
            }catch{$proof.Errors.Add("$app : "+$_.Exception.Message)}
            finally{
                if($instance){if($app -eq 'MTT'){Close-Mtt $instance}else{[MttResponseProbe]::ClearTopMost($instance.Handle);$instance.Window.Quit()}}
            }
        }
    }finally{
        try{[MttResponseProbe]::WheelLines($old);$proof.Restored=([MttResponseProbe]::WheelLines() -eq $old)}catch{$proof.Errors.Add('Could not restore original wheel setting: '+$_.Exception.Message)}
        $proof | ConvertTo-Json -Depth 6 | Set-Content -Encoding UTF8 (Join-Path $out.FullName 'wheel-distance.json')
    }
    $strictAppPasses=@($proof.Cases | Where-Object {$_.App -eq 'MTT' -and $_.Passed})
    if(-not $proof.Restored -or $proof.Errors.Count -gt 0 -or $proof.Cases.Count -ne 7 -or $strictAppPasses.Count -ne 6 -or -not $proof.NativeComparison.Observed){throw 'Native wheel-distance proof incomplete. Inspect wheel-distance.json and screenshots.'}
    Write-Host 'PASS all six BD Explorer configured-distance checks, real native Explorer comparison captured, original wheel setting restored. Exact equality is reported separately in NativeComparison.'
}
if($VerifyWheelDistance){Verify-WheelDistance;exit 0}
$os=Get-CimInstance Win32_OperatingSystem
$meta=[ordered]@{OS=$os.Caption;Build=$os.BuildNumber;CandidateSHA256=(Get-FileHash -LiteralPath $exe).Hash;ProfileLegacyScrollInterpolation=$true;SearchFixtureMiB=$SearchMiB;Trials=$Trials;Screen=[Windows.Forms.Screen]::PrimaryScreen.Bounds.ToString()}
foreach($app in @('MTT','Explorer')){
    foreach($spec in @(@{Phase='idle-drag';Path=$dragPath;Kinds=@('marquee','marquee-update');Count=$Trials},@{Phase='idle-wheel';Path=$wheelPath;Kinds=@('wheel');Count=$Trials},@{Phase='content-search';Path=$searchPath;Kinds=@('wheel');Count=1},@{Phase='content-search';Path=$searchPath;Kinds=@('marquee');Count=1},@{Phase='content-search';Path=$searchPath;Kinds=@('marquee-update');Count=1})){
        if($spec.Phase -eq 'content-search' -and $SearchMiB -eq 0){continue}
        $instance=$null
        try {
            $instance=if($app -eq 'MTT'){Open-Mtt $spec.Path}else{Open-Explorer $spec.Path}
            $h=$instance.Handle
            if($spec.Phase -eq 'content-search'){
                if($app -eq 'MTT'){Mtt-Search $h}else{Explorer-Search $h}
                # Do not assume the search result area is the old file listing.
                # Require visible search activity plus real, content-only results.
                $deadline=[DateTime]::UtcNow.AddSeconds(20);$ready=$false
                do {
                    if((Progress $h $app) -and ((Find-Name $h 'Item-0000.txt') -or (Find-Name $h 'Item-0000'))){$ready=$true;break}
                    Start-Sleep -Milliseconds 35
                }while([DateTime]::UtcNow -lt $deadline)
                if(-not $ready){throw 'Could not observe active content search together with content-only fixture rows'}
            }else{
                if($app -eq 'MTT'){$null=Wait-Name $h '240 items'}
                else{Start-Sleep -Milliseconds 650}
            }
            Measure-Case $h $app $spec.Phase $spec.Kinds $spec.Count
        }catch{$errors.Add("$app $($spec.Phase): "+$_.Exception.Message)}
        finally{
            if($instance){if($app -eq 'MTT'){Close-Mtt $instance}else{[MttResponseProbe]::ClearTopMost($instance.Handle);$instance.Window.Quit()}}
        }
    }
}
$result=[ordered]@{Metadata=$meta;Trials=$rows;Inconclusive=$errors;Method='Real Win32 cursor/mouse input; desktop GDI BitBlt samples. Bounds are observation intervals, not exact physical display latency. Explorer and MTT use synthetic details views and same DPI; wheel delta is identical but scroll distance may differ.'}
$result | ConvertTo-Json -Depth 10 | Set-Content -Encoding UTF8 (Join-Path $out.FullName 'latency.json')
foreach($g in ($rows | Where-Object Status -eq 'observed' | Group-Object -Property { "$($_.App)/$($_.Phase)/$($_.Measurement.Kind)" })){
    $v=@($g.Group.Measurement.UpperBoundMs | Sort-Object)
    $median=$v[[int][Math]::Floor(($v.Count-1)/2)]
    Write-Host ("{0}: {1} valid observations, median sampled upper bound {2:F1}ms; min/max {3:F1}/{4:F1}ms" -f $g.Name,$v.Count,$median,$v[0],$v[-1])
}
foreach($e in $errors){Write-Warning $e}
# A benchmark with no valid idle proof is failed, rather than passing on an
# inaccessible desktop. Concurrent-search measurements remain explicitly
# inconclusive when search completed too quickly to prove overlap.
foreach($app in @('MTT','Explorer')){
    foreach($kind in @('wheel','marquee','marquee-update')){
        if(-not ($rows | Where-Object {$_.App -eq $app -and $_.Phase -like 'idle-*' -and $_.Status -eq 'observed' -and $_.Measurement.Kind -eq $kind})){
            throw "No verified $app idle $kind sample. Inspect latency.json before claiming success."
        }
    }
}
