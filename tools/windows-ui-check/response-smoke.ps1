# Artifact-only, real-input/desktop-pixel latency smoke test. Run in a fresh
# disposable Windows desktop job; never on a user's live desktop.
param(
    [Parameter(Mandatory=$true)][string]$Candidate,
    [ValidateRange(1,12)][int]$Trials=5,
    [ValidateRange(0,600)][int]$SearchMiB=300,
    [switch]$WheelOnly,
    [switch]$LegacyListGeometry,
    [switch]$FrameTrace,
    [ValidateSet('default','opaque-hwnd','force-present')][string]$Presentation='default',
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
    public static void Move(IntPtr hwnd,int x,int y) { CheckPoint(hwnd,x,y); if(!SetCursorPos(x,y)) throw new InvalidOperationException("Cursor move failed"); }
    public static void Click(IntPtr hwnd,int x,int y) { Move(hwnd,x,y); Thread.Sleep(100); CheckPoint(hwnd,x,y); mouse_event(2,0,0,0,UIntPtr.Zero); Thread.Sleep(50); mouse_event(4,0,0,0,UIntPtr.Zero); }
    public static void CtrlClick(IntPtr hwnd,int x,int y) {
        Move(hwnd,x,y); Thread.Sleep(150); CheckPoint(hwnd,x,y);
        keybd_event(0x11,0,0,UIntPtr.Zero);
        try {
            Thread.Sleep(500); if(GetAsyncKeyState(0x11)>=0) throw new InvalidOperationException("Ctrl not held");
            CheckPoint(hwnd,x,y); mouse_event(2,0,0,0,UIntPtr.Zero); Thread.Sleep(130); mouse_event(4,0,0,0,UIntPtr.Zero);
            Thread.Sleep(800);
        } finally { keybd_event(0x11,0,2,UIntPtr.Zero); }
    }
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
    private static int InkChanged(byte[] a,byte[] b) {
        int count=0;
        for(int i=0;i<a.Length;i+=4) {
            int sa=a[i]+a[i+1]+a[i+2], sb=b[i]+b[i+1]+b[i+2];
            // Compare dark filename glyphs, ignoring differences in light hover/selection fill.
            if(Math.Min(sa,sb)<420 && Math.Abs(sa-sb)>90) count++;
        }
        return count;
    }
    private static bool MarqueeEdge(byte[] a,byte[] b,int w,int h,int ex,int ey) {
        // The selection preview can paint whole rows. Require a blue stroke at
        // the actual mouse endpoint, not only a changed row-fill color.
        for(int x=Math.Max(0,ex-4);x<Math.Min(w,ex+5);x++) {
            int n=0; for(int y=0;y<Math.Min(h,ey-3);y++) { int i=(y*w+x)*4;
                if((b[i]-b[i+2])-(a[i]-a[i+2])>=34) n++; }
            if(n>=10) return true;
        }
        for(int y=Math.Max(0,ey-4);y<Math.Min(h,ey+5);y++) {
            int n=0; for(int x=0;x<Math.Min(w,ex-3);x++) { int i=(y*w+x)*4;
                if((b[i]-b[i+2])-(a[i]-a[i+2])>=34) n++; }
            if(n>=10) return true;
        }
        return false;
    }
    public sealed class Sample { public double BeginMs,EndMs; public int ChangedPixels,InkChangedPixels; public bool EndpointEdge; }
    public sealed class Measurement {
        public string Kind,Status,ResetMode;
        public int InputX,InputY,DestinationX,DestinationY,RegionX,RegionY,RegionWidth,RegionHeight,Threshold,BaselineChangedPixels,WheelDelta;
        public double InputCallMs,LowerBoundMs,UpperBoundMs,RestoreChangedPixels,ResetUpperBoundMs;
        public bool ResetObserved;
        public List<Sample> Samples=new List<Sample>();
        public List<Sample> ResetSamples=new List<Sample>();
    }
    public static Measurement Measure(IntPtr hwnd,string kind,int x,int y,int endX,int endY,int sx,int sy,int w,int h,int wheelDelta,string evidencePrefix,bool cancelDrag) {
        bool drag=kind=="marquee" || kind=="marquee-update";
        bool update=kind=="marquee-update";
        var m=new Measurement{Kind=kind,Status="timeout",ResetMode=drag?(cancelDrag?"escape+release":"release"):"reverse-wheel",InputX=x,InputY=y,DestinationX=endX,DestinationY=endY,RegionX=sx,RegionY=sy,RegionWidth=w,RegionHeight=h,WheelDelta=wheelDelta,Threshold=drag?Math.Max(28,w*h/8):Math.Max(120,w*h/500)};
        CheckPoint(hwnd,x,y); CheckPoint(hwnd,sx,sy); CheckPoint(hwnd,sx+w-1,sy+h-1);
        if(GetAsyncKeyState(1)<0 || GetAsyncKeyState(0x10)<0 || GetAsyncKeyState(0x11)<0 || GetAsyncKeyState(0x12)<0) throw new InvalidOperationException("Mouse or modifier already held");
        Move(hwnd,x,y); Thread.Sleep(350);
        bool pressed=false;
        try {
            if(drag) {
                mouse_event(2,0,0,0,UIntPtr.Zero); pressed=true; Thread.Sleep(160);
                if(GetAsyncKeyState(1)>=0) throw new InvalidOperationException("Marquee press not held");
            }
            if(update) {
                int ix=endX-48,iy=endY-48;
                using(var initial=new ScreenRegion(ix-26,iy-26,36,36)) {
                    byte[] initialBefore=initial.Capture(); Move(hwnd,ix,iy);
                    var initialWatch=Stopwatch.StartNew(); bool seen=false;
                    while(initialWatch.ElapsedMilliseconds<2500) {
                        var f=initial.Capture();
                        if(Changed(initialBefore,f,true)>=80 && MarqueeEdge(initialBefore,f,36,36,26,26)) { seen=true;break; }
                        Thread.Sleep(8);
                    }
                    if(!seen) { m.Status="inconclusive-initial-marquee-not-visible"; return m; }
                }
                Thread.Sleep(120);
            }
            using(var c=new ScreenRegion(sx,sy,w,h)) {
                var before=c.Capture(); Thread.Sleep(140);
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
                while(sw.ElapsedMilliseconds<2500) {
                    if(GetForegroundWindow()!=hwnd) throw new InvalidOperationException("Foreground changed during sample");
                    double begin=sw.Elapsed.TotalMilliseconds;
                    var frame=c.Capture(); double end=sw.Elapsed.TotalMilliseconds;
                    int changed=Changed(before,frame,drag),ink=InkChanged(before,frame);
                    bool edge=drag && MarqueeEdge(before,frame,w,h,endX-sx,endY-sy);
                    m.Samples.Add(new Sample{BeginMs=begin,EndMs=end,ChangedPixels=changed,InkChangedPixels=ink,EndpointEdge=edge});
                    if(changed>=m.Threshold && (drag?edge:ink>=25)) {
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
                    if(cancelDrag) {
                        var reset=Stopwatch.StartNew(); int stable=0;
                        while(reset.ElapsedMilliseconds<2500) {
                            var f=c.Capture(); m.RestoreChangedPixels=Changed(before,f,true);
                            if(m.RestoreChangedPixels<m.Threshold) stable++; else stable=0;
                            if(stable>=3) {m.ResetObserved=true;m.ResetUpperBoundMs=reset.Elapsed.TotalMilliseconds;break;}
                            Thread.Sleep(30);
                        }
                    }
                } else if(m.Status=="observed") {
                    // Do not send another input until the previous down event was
                    // visually observed. Confirm reverse direction with the original
                    // dark filename glyphs in consecutive real desktop captures.
                    if(GetForegroundWindow()!=hwnd) throw new InvalidOperationException("Wheel reset target lost focus");
                    Thread.Sleep(280);
                    var reset=Stopwatch.StartNew();mouse_event(0x0800,0,0,-wheelDelta,UIntPtr.Zero);
                    int stable=0;
                    while(reset.ElapsedMilliseconds<3500) {
                        if(GetForegroundWindow()!=hwnd) throw new InvalidOperationException("Wheel reset lost focus");
                        double begin=reset.Elapsed.TotalMilliseconds;var f=c.Capture();double end=reset.Elapsed.TotalMilliseconds;
                        int changed=Changed(before,f,false),ink=InkChanged(before,f);
                        m.RestoreChangedPixels=changed;m.ResetSamples.Add(new Sample{BeginMs=begin,EndMs=end,ChangedPixels=changed,InkChangedPixels=ink});
                        if(ink<=16) stable++; else stable=0;
                        if(stable>=3) {m.ResetObserved=true;m.ResetUpperBoundMs=end;WriteBmp(evidencePrefix+"-restored.bmp",f,w,h);break;}
                        Thread.Sleep(30);
                    }
                }
            }
        } finally { if(pressed) mouse_event(4,0,0,0,UIntPtr.Zero); }
        return m;
    }
}
'@
$null=[MttResponseProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
$out=New-Item -ItemType Directory -Path $OutputDirectory -Force
trap {
    ($_ | Out-String) + "`n" + $_.ScriptStackTrace | Set-Content -Encoding UTF8 (Join-Path $out.FullName 'fatal-error.txt')
    exit 1
}
if($FrameTrace){$env:MTT_TRACE_FRAME_GAPS='1'}
if($Presentation -eq 'opaque-hwnd'){$env:MTT_DX12_SWAPCHAIN='hwnd';$env:MTT_MAIN_TRANSPARENT='0'}
if($Presentation -eq 'force-present'){$env:MTT_WGPU_PRESENT_UNCHANGED='1'}
if($WheelOnly){$SearchMiB=0}
if($LegacyListGeometry -and -not $WheelOnly){throw 'Legacy coordinate fallback is limited to the prior artifact wheel comparison.'}
$env:BD_TRACE_ENABLED=if($FrameTrace){'true'}else{'false'}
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
        $d=Join-Path $searchPath ('Miss-{0:D2}' -f [int][Math]::Floor($i/100))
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
      ('dual_panel_enabled','false'),('minimize_to_tray','false'),('window_is_maximized','false'),
      ('startup_location','computer'),('diagnostic_mode',os.environ['BD_TRACE_ENABLED']),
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
    # The app applies its persisted geometry during startup. Reassert maximize
    # after that and wait for the real working-area-sized client, not an early
    # 920x616 restored-window rectangle.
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
    if($status -eq 'observed' -and $m.ResetMode -ne 'release' -and -not $m.ResetObserved){$status='inconclusive-reset-not-observed'}
    if($phase -eq 'content-search' -and (-not $before -or -not $after)){$status='inconclusive-search-not-confirmed'}
    $o=[pscustomobject]@{App=$app;Phase=$phase;Trial=$trial;Status=$status;Dpi=$dpi;SearchBefore=$before;SearchAfter=$after;Measurement=$m}
    $rows.Add($o)
    Write-Host ("{0} {1} {2} {3}: {4}; interval {5:F1}–{6:F1} ms; restored={7} in {8:F1}ms" -f $app,$phase,$m.Kind,$trial,$status,$m.LowerBoundMs,$m.UpperBoundMs,$m.ResetObserved,$m.ResetUpperBoundMs)
}
function Read-CopiedPaths([IntPtr]$h,[int]$seconds=8){
    if([MttResponseProbe]::GetForegroundWindow() -ne $h -or [MttResponseProbe]::GetAsyncKeyState(1) -lt 0 -or [MttResponseProbe]::GetAsyncKeyState(0x11) -lt 0){throw 'Unexpected pointer/key state before clipboard proof'}
    [Windows.Forms.Clipboard]::Clear(); Send-Keys $h '^c'
    $deadline=[DateTime]::UtcNow.AddSeconds($seconds)
    do {
        Start-Sleep -Milliseconds 200
        if([MttResponseProbe]::GetForegroundWindow() -ne $h){throw 'Lost focus during clipboard proof'}
        if([Windows.Forms.Clipboard]::ContainsFileDropList()){
            return @([Windows.Forms.Clipboard]::GetFileDropList() | ForEach-Object {[IO.Path]::GetFullPath($_)})
        }
    }while([DateTime]::UtcNow -lt $deadline)
}
function Verify-LegacyFirstRow([IntPtr]$h,[Drawing.Rectangle]$r){
    # The prior details renderer predates named UIA file rows. Never treat a
    # coordinate or pixels alone as a fixture identity: use native selection
    # and CF_HDROP to establish the exact synthetic file before measuring.
    if([MttResponseProbe]::Title($h) -notlike '*MTT File Manager*' -or $r.Width -ne 1024 -or $r.Height -lt 610){throw 'Legacy fallback requires the original MTT title and verified 1024-pixel details layout.'}
    Shot $h 'legacy-layout-before-selection'
    $null=Wait-Name $h '240 items'
    $expected=[IO.Path]::GetFullPath((Join-Path $wheelPath 'Item-0000.txt'))
    $x=$r.Left+270; $rowsY=@(174,170,182,158,190)
    $attempts=[Collections.Generic.List[object]]::new()
    $found=$null
    foreach($dy in $rowsY){
        $y=$r.Top+$dy
        [MttResponseProbe]::Click($h,$x,$y); Start-Sleep -Milliseconds 1500
        $paths=@(Read-CopiedPaths $h)
        $attempts.Add([pscustomobject]@{X=$x;Y=$y;Copied=$paths})
        if($paths.Count -eq 1 -and $paths[0] -ieq $expected){$found=$dy;break}
    }
    $proof=[ordered]@{Expected=$expected;Attempts=$attempts;Verified=$null -ne $found;Cleared=$false;Region=$null}
    if($null -eq $found){$proof | ConvertTo-Json -Depth 5 | Set-Content -Encoding UTF8 (Join-Path $out.FullName 'legacy-row-proof.json');throw 'Native clipboard did not establish the exact first fixture filename.'}
    [MttResponseProbe]::Move($h,($r.Left+800),($r.Top+48));Start-Sleep -Milliseconds 700
    Shot $h 'legacy-row-selected'
    $clear=Find-Name $h 'Select none'
    if($clear -and $clear.Current.IsEnabled){Click-Element $h $clear} else {[MttResponseProbe]::CtrlClick($h,$x,($r.Top+$found))}
    Start-Sleep -Milliseconds 1200
    $proof.Cleared=(@(Read-CopiedPaths $h 4).Count -eq 0)
    $proof.Region=@{X=$r.Left+208;Y=$r.Top+$found-10;Width=186;Height=190}
    $proof | ConvertTo-Json -Depth 5 | Set-Content -Encoding UTF8 (Join-Path $out.FullName 'legacy-row-proof.json')
    if(-not $proof.Cleared){throw 'Legacy row selection did not clear; comparison is inconclusive.'}
    [MttResponseProbe]::Move($h,($r.Left+800),($r.Top+48));Start-Sleep -Seconds 2
    Shot $h 'legacy-row-deselected'
    Write-Host "Verified exact native CF_HDROP $expected and selection cleared; prior ROI $($proof.Region.X),$($proof.Region.Y)"
    return $proof.Region
}
function Measure-Case([IntPtr]$h,[string]$app,[string]$phase,[string[]]$kinds,[int]$count){
    $dpi=[MttResponseProbe]::GetDpiForWindow($h)
    if($dpi -ne 96){throw "Expected shared 96 DPI, got $dpi"}
    $r=Bounds $h
    if($phase -like 'idle-*') { Start-Sleep -Seconds 4 }
    # Move off the rows before evaluating blank geometry; hover can tint them.
    [MttResponseProbe]::Move($h,($r.Left+[int]($r.Width*.60)),($r.Top+48))
    Start-Sleep -Milliseconds 500
    # Anchor the wheel capture on the actual first file's accessible row when
    # exposed. Capture only name-column pixels, not progress/footer controls.
    $first=Find-Name $h 'Item-0000.txt';if(-not $first){$first=Find-Name $h 'Item-0000'}
    if($first){
        $b=$first.Current.BoundingRectangle
        $wheelX=[int]($b.Left+8);$wheelY=[int]($b.Top+2)
    }elseif($LegacyListGeometry -and $app -eq 'MTT' -and $phase -eq 'idle-wheel'){
        $region=Verify-LegacyFirstRow $h $r
        $wheelX=$region.X;$wheelY=$region.Y
    }else{throw 'First synthetic filename not visible; no meaningful measurement'}
    if($wheelX+190 -gt $r.Right -or $wheelY+190 -gt $r.Bottom-48){throw "Unexpected row capture bounds: $wheelX,$wheelY"}
    $cursorX=[int]($r.Left+$r.Width*.78);$cursorY=[int]($r.Top+$r.Height*.55)
    # Find a verified blank rectangle away from row labels and scrollbars.
    $drag=$null
    if($kinds -contains 'marquee' -or $kinds -contains 'marquee-update'){
        $columns=if($app -eq 'MTT'){@(.55,.60,.48,.70,.80)}else{@(.80,.78,.75,.70,.59,.45)}
        foreach($dy in @(.49,.58,.68,.37)){
            foreach($dx in $columns){
                $x=[int]($r.Left+$r.Width*$dx);$y=[int]($r.Top+$r.Height*$dy)
                if($x+140 -ge $r.Right-36 -or $y+108 -ge $r.Bottom-38){continue}
                if([MttResponseProbe]::IsBlankLight($h,$x+4,$y+4,132,100)){$drag=@($x,$y);break}
            }
            if($drag){break}
        }
        if(-not $drag){$errors.Add("$app $phase marquee: no verified blank interior; inconclusive")}
    }
    Shot $h ("$app-$phase-$($kinds[0])-before")
    $blocked=@{}
    for($i=0;$i -lt $count;$i++){
        foreach($kind in $kinds){
            if($blocked.ContainsKey($kind)){continue}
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
                    $m=[MttResponseProbe]::Measure($h,$kind,$x,$y,($x+140),($y+108),($x+100),($y+70),52,52,0,$evidence,($phase -ne 'content-search'))
                }else{continue}
                if($phase -eq 'content-search'){$after=Progress $h $app}
                Record $app $phase $i $m $before $after $dpi
                if($phase -like 'idle-*' -and -not $m.ResetObserved){
                    $blocked[$kind]=$true
                    $errors.Add("$app $phase $kind reset not proven; further trials stopped to avoid attributing queued input to new motion")
                }
            }catch{$errors.Add("$app $phase $kind trial ${i}: "+$_.Exception.Message)}
        }
    }
    Shot $h ("$app-$phase-$($kinds[0])-after")
}
$os=Get-CimInstance Win32_OperatingSystem
$meta=[ordered]@{OS=$os.Caption;Build=$os.BuildNumber;CandidateSHA256=(Get-FileHash -LiteralPath $exe).Hash;ProfileLegacyScrollInterpolation=$true;LegacyListGeometry=[bool]$LegacyListGeometry;SearchFixtureMiB=$SearchMiB;Trials=$Trials;Presentation=$Presentation;FrameTrace=[bool]$FrameTrace;GPU=@(Get-CimInstance Win32_VideoController | Select-Object -Property @('Name','DriverVersion','AdapterRAM'));Screen=[Windows.Forms.Screen]::PrimaryScreen.Bounds.ToString()}
foreach($app in @('MTT','Explorer')){
    foreach($spec in @(@{Phase='idle-drag';Path=$dragPath;Kinds=@('marquee','marquee-update');Count=$Trials},@{Phase='idle-wheel';Path=$wheelPath;Kinds=@('wheel');Count=$Trials},@{Phase='content-search';Path=$searchPath;Kinds=@('wheel');Count=1},@{Phase='content-search';Path=$searchPath;Kinds=@('marquee');Count=1},@{Phase='content-search';Path=$searchPath;Kinds=@('marquee-update');Count=1})){
        if($spec.Phase -eq 'content-search' -and $SearchMiB -eq 0){continue}
        if($WheelOnly -and $spec.Phase -ne 'idle-wheel'){continue}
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
if($FrameTrace){
    $diagnosticLog=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager\logs\diagnostic.log'
    if(Test-Path -LiteralPath $diagnosticLog){Copy-Item -LiteralPath $diagnosticLog -Destination (Join-Path $out.FullName 'app-diagnostic.log')}
    else{$errors.Add('Requested app diagnostic log not found')}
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
    $required=if($WheelOnly){@('wheel')}else{@('wheel','marquee','marquee-update')}
    foreach($kind in $required){
        if(-not ($rows | Where-Object {$_.App -eq $app -and $_.Phase -like 'idle-*' -and $_.Status -eq 'observed' -and $_.Measurement.Kind -eq $kind})){
            throw "No verified $app idle $kind sample. Inspect latency.json before claiming success."
        }
    }
}
