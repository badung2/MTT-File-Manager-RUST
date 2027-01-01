# Actual product acceptance: run on a fresh, disposable CI desktop.
# No injected renderer, direct external ShowWindow of BD Explorer, or Cargo.
param([Parameter(Mandatory=$true)][string]$Candidate,
      [Parameter(Mandatory=$true)][switch]$DisposableCi,
      [Parameter(Mandatory=$true)][ValidatePattern('^[0-9a-fA-F]{64}$')][string]$ExpectedSha256,
      [Alias('RapidCadenceDiagnostic')][switch]$RapidCadence,
      [ValidateSet('both','max','normal')][string]$RapidCadenceMode='both',
      [ValidateSet('both','still','hover')][string]$RapidCadencePointer='both')
$ErrorActionPreference='Stop'
if(-not $DisposableCi -or $env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP -or -not $env:GITHUB_WORKSPACE) {throw 'Disposable Windows Actions desktop only.'}
if([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA'){throw 'Run in STA.'}
Add-Type -AssemblyName @('System.Drawing','System.Windows.Forms','UIAutomationClient','UIAutomationTypes')
Add-Type -ReferencedAssemblies System.Drawing @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
public sealed class OpenAnimationCapture {
    [StructLayout(LayoutKind.Sequential)] public struct Rect {public int Left,Top,Right,Bottom;}
    [StructLayout(LayoutKind.Sequential)] struct Point {public int X,Y;}
    [StructLayout(LayoutKind.Sequential)] struct AnimationInfo {public uint Size; public int MinAnimate;}
    public sealed class Settings {
        public bool ClientAnimation;
        public bool MinimizeRestoreAnimation;
    }
    public sealed class Sample {
        public double Ms;
        public int Changed;
        public int Final;
        public int Intermediate;
        public int Black;
        public int CoherentMixed;
        public int ActualStructure;
        public int DiscriminatingPixels;
        public bool FixedCoordinateCoherent,CenteredCoherent;
    }
    public sealed class CenteredSample {
        public double Ms,CenterAlpha,LeftAlpha,RightAlpha,TopAlpha,BottomAlpha,MinimumEdgeBaseline,LeftBaseline,RightBaseline,TopBaseline,BottomBaseline;
        public bool Centered,ExactRootGeometry,ColorGates;
        public int ScaledActualStructure,StructureWitnesses;
        public string Image;
    }
    public sealed class NativeSample {
        public double Ms,EndMs;
        public bool Visible,Held,Iconic,Foreground,OwnerCloak,OwnerGeometry;
        public double OwnerRoiBackgroundMatch=-1,CloseBackgroundFraction=-1,CloseMixedFraction=-1;
        public int Cloaked;
        public long Hwnd;
    }
    public sealed class OpeningLogSnapshot {
        public long Bytes,AtEpochMs;
        public string[] Lines;
    }
    public sealed class CadenceOpen {
        public double NativeReadyMs=-1,PassiveMoveMs=-1,FirstUncloakedVisibleMs=-1;
        public int PollSamples,VisibleCloakedSamples;
    }
    public sealed class Result {
        public string Stage;
        public long MarkEpochMs;
        public double MarkToFirstChangedMs=-1,MarkToFirstNearFinalMs=-1;
        public double NativeCallMs;
        public int LauncherPid;
        public double LauncherObservedMs=-1,LauncherCreatedMs=-1;
        public double FirstNativeVisibleMs=-1, ActualForegroundMs=-1, AccessibleMarkerMs=-1, NativeResponseMs=-1;
        public double MedianIntervalMs;
        public int DiscriminatingPixels;
        public int StructureWitnesses;
        public int TransitionalFrames;
        public int BlankChangedFrames;
        public int CoherentOpeningFrames,FixedCoordinateCoherentFrames;
        public int CenteredOpeningFrames,VisibleRootSamples,VisibleRootGeometryChanges;
        public long ObservedRootHwnd;
        public CenteredSample[] CenteredSamples;
        public double FirstNonblankContentMs=-1;
        public Sample[] Samples;
        public NativeSample[] NativeSamples;
    }
    private sealed class Frame {
        public double Ms;
        public int[] Pixels;
        public long RootHwnd;
        public Rect RootBounds,ClientBounds;
        public bool RootUncloaked;
        public NativeSample Native;
    }
    [DllImport("user32.dll")] static extern bool SystemParametersInfoW(uint action,uint param,ref int data,uint flags);
    [DllImport("user32.dll")] static extern bool SystemParametersInfoW(uint action,uint param,ref AnimationInfo data,uint flags);
    [DllImport("user32.dll")] static extern bool SystemParametersInfoW(uint action,uint param,IntPtr data,uint flags);
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd,int show);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd,out Rect r);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr hwnd,StringBuilder text,int max);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd,StringBuilder text,int max);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern IntPtr GetPropW(IntPtr hwnd,string name);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent,EnumProc callback,IntPtr data);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr hwnd,out Rect r);
    [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr hwnd,ref Point p);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] static extern void mouse_event(uint f,uint x,uint y,int data,UIntPtr extra);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point p);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr hwnd,uint flags);
    [DllImport("user32.dll",EntryPoint="GetWindowLongPtrW")] static extern IntPtr GetWindowLongPtr(IntPtr hwnd,int index);
    [DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr hwnd,uint msg,IntPtr wp,IntPtr lp);
    [DllImport("user32.dll")] static extern IntPtr SendMessageTimeoutW(IntPtr hwnd,uint msg,IntPtr wp,IntPtr lp,uint flags,uint timeout,out UIntPtr result);
    public static bool Responds(IntPtr hwnd){UIntPtr result;return SendMessageTimeoutW(hwnd,0,IntPtr.Zero,IntPtr.Zero,3,1000,out result)!=IntPtr.Zero;}
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr hwnd,int attr,out int value,int bytes);
    [DllImport("dwmapi.dll")] static extern int DwmIsCompositionEnabled(out int enabled);
    delegate bool EnumProc(IntPtr hwnd,IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback,IntPtr data);
    public static Settings ReadSettings(){
        int client=0; AnimationInfo a=new AnimationInfo{Size=(uint)Marshal.SizeOf(typeof(AnimationInfo))};
        if(!SystemParametersInfoW(0x1042,0,ref client,0)||!SystemParametersInfoW(0x48,a.Size,ref a,0))
            throw new InvalidOperationException("Cannot read actual Windows animation preferences.");
        return new Settings{ClientAnimation=client!=0,MinimizeRestoreAnimation=a.MinAnimate!=0};
    }
    public static Settings Both(bool enabled){return new Settings{ClientAnimation=enabled,MinimizeRestoreAnimation=enabled};}
    public static void ApplySettings(Settings s){
        AnimationInfo a=new AnimationInfo{Size=(uint)Marshal.SizeOf(typeof(AnimationInfo)),MinAnimate=s.MinimizeRestoreAnimation?1:0};
        // Session-only, send setting change; never persist machine/user changes.
        if(!SystemParametersInfoW(0x1043,0,new IntPtr(s.ClientAnimation?1:0),2)
           || !SystemParametersInfoW(0x49,a.Size,ref a,2))
            throw new InvalidOperationException("Cannot apply temporary Windows animation preferences.");
        var actual=ReadSettings();
        if(actual.ClientAnimation!=s.ClientAnimation||actual.MinimizeRestoreAnimation!=s.MinimizeRestoreAnimation)
            throw new InvalidOperationException("Windows animation preference did not take effect.");
    }
    public static bool DwmEnabled(){int v;return DwmIsCompositionEnabled(out v)==0&&v!=0;}
    public static int Cloak(IntPtr hwnd){int v;return DwmGetWindowAttribute(hwnd,14,out v,4)==0?v:-1;}
    public static bool NoRedirection(IntPtr hwnd){return (GetWindowLongPtr(hwnd,-20).ToInt64()&0x00200000L)!=0;}
    public static Rect Bounds(IntPtr hwnd){Rect r;if(!GetWindowRect(hwnd,out r))throw new InvalidOperationException("Window geometry unavailable");return r;}
    public static uint Pid(IntPtr hwnd){uint p;GetWindowThreadProcessId(hwnd,out p);return p;}
    public static Rect ClientScreenBounds(IntPtr hwnd){
        Rect r;Point p=new Point();
        if(!GetClientRect(hwnd,out r)||!ClientToScreen(hwnd,ref p))throw new InvalidOperationException("No root client geometry.");
        return new Rect{Left=p.X,Top=p.Y,Right=p.X+r.Right-r.Left,Bottom=p.Y+r.Bottom-r.Top};
    }
    private static bool SameRect(Rect a,Rect b){return a.Left==b.Left&&a.Top==b.Top&&a.Right==b.Right&&a.Bottom==b.Bottom;}
    public static bool Hold(IntPtr hwnd){return GetPropW(hwnd,"MTT.FileManager.ResidentInitialVisibilityHold")!=IntPtr.Zero;}
    public static bool OwnerCloak(IntPtr hwnd){return GetPropW(hwnd,"MTT.FileManager.DiagnosticOwnerCloak")!=IntPtr.Zero;}
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindowW(string cls,string title);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk,byte scan,uint flags,UIntPtr extra);
    public static uint HitPid(int x,int y){return Pid(WindowFromPoint(new Point{X=x,Y=y}));}
    public static void ClickFixture(int x,int y,uint pid){
        if(HitPid(x,y)!=pid)throw new InvalidOperationException("Underlying fixture click would hit different process.");
        SetCursorPos(x,y);mouse_event(2,0,0,0,UIntPtr.Zero);Thread.Sleep(45);mouse_event(4,0,0,0,UIntPtr.Zero);
    }
    public static void OpenTaskSwitcher(){keybd_event(0x11,0,0,UIntPtr.Zero);keybd_event(0x12,0,0,UIntPtr.Zero);keybd_event(9,0,0,UIntPtr.Zero);Thread.Sleep(70);keybd_event(9,0,2,UIntPtr.Zero);keybd_event(0x12,0,2,UIntPtr.Zero);keybd_event(0x11,0,2,UIntPtr.Zero);}
    public static void EscapeTaskSwitcher(){keybd_event(0x1b,0,0,UIntPtr.Zero);Thread.Sleep(35);keybd_event(0x1b,0,2,UIntPtr.Zero);}
    public static IntPtr ArgusChild(IntPtr parent){
        IntPtr result=IntPtr.Zero;
        EnumChildWindows(parent,(hwnd,_)=>{
            var cls=new StringBuilder(128);GetClassName(hwnd,cls,cls.Capacity);
            var title=new StringBuilder(128);GetWindowText(hwnd,title,title.Capacity);
            if(cls.ToString()!="Zed::Window"||title.Length==0||Pid(hwnd)==Pid(parent))return true;
            result=hwnd;return false;
        },IntPtr.Zero);return result;
    }
    public static IntPtr Find(uint pid,string marker,string cls,bool includeHidden){
        IntPtr result=IntPtr.Zero;
        EnumWindows((hwnd,_)=>{
            if(!includeHidden&&(!IsWindowVisible(hwnd)||IsIconic(hwnd)||Cloak(hwnd)>0))return true;
            if(pid!=0 && Pid(hwnd)!=pid)return true;
            var b=new StringBuilder(256);GetWindowText(hwnd,b,b.Capacity);
            if(!b.ToString().Contains(marker))return true;
            if(!String.IsNullOrEmpty(cls)){b.Clear();GetClassName(hwnd,b,b.Capacity);if(b.ToString()!=cls)return true;}
            result=hwnd;return false;
        },IntPtr.Zero);return result;
    }
    public static void Focus(IntPtr hwnd){
        SetForegroundWindow(hwnd);
        for(int n=0;n<5&&GetForegroundWindow()!=hwnd;n++){Thread.Sleep(150);SetForegroundWindow(hwnd);}
        if(GetForegroundWindow()!=hwnd)throw new InvalidOperationException("Target is not foreground.");
    }
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    public static bool CopyKeysReleased(){return GetAsyncKeyState(0x11)>=0&&GetAsyncKeyState(0x10)>=0&&GetAsyncKeyState(0x12)>=0&&GetAsyncKeyState(0x01)>=0;}
    public static double SelectedRowPixels(IntPtr hwnd,int x,int y,int w,int h){
        if(GetForegroundWindow()!=hwnd||w<150||h<12)return 0;
        int left=x+w/4,right=x+w*3/5,top=y+h/3,bottom=y+h*2/3;
        if(GetAncestor(WindowFromPoint(new Point{X=left,Y=top}),2)!=hwnd||
           GetAncestor(WindowFromPoint(new Point{X=right-1,Y=bottom-1}),2)!=hwnd)return 0;
        using(var b=new Bitmap(right-left,bottom-top)){
            using(var g=Graphics.FromImage(b))g.CopyFromScreen(left,top,0,0,b.Size);
            int match=0,count=0;
            // Fixture explicitly uses the app's dark selection fill
            // (40,60,90); sampling its blank name-cell space avoids glyphs.
            for(int py=0;py<b.Height;py+=2)for(int px=0;px<b.Width;px+=6){
                var c=b.GetPixel(px,py);count++;
                if(Math.Abs(c.R-40)+Math.Abs(c.G-60)+Math.Abs(c.B-90)<=12)match++;
            }
            return count>0?(double)match/count:0;
        }
    }
    public static void ClickAt(IntPtr hwnd,int x,int y){
        if(GetForegroundWindow()!=hwnd)throw new InvalidOperationException("Row click would require forced foreground.");
        if(GetAncestor(WindowFromPoint(new Point{X=x,Y=y}),2)!=hwnd)throw new InvalidOperationException("File row point covered.");
        if(!SetCursorPos(x,y))throw new InvalidOperationException("Could not position physical row pointer.");
        Thread.Sleep(80);
        Point actual;
        if(!GetCursorPos(out actual)||actual.X!=x||actual.Y!=y||GetForegroundWindow()!=hwnd||
           GetAncestor(WindowFromPoint(actual),2)!=hwnd||!CopyKeysReleased())
            throw new InvalidOperationException("Physical row click target/focus/keys changed.");
        mouse_event(2,0,0,0,UIntPtr.Zero);Thread.Sleep(60);mouse_event(4,0,0,0,UIntPtr.Zero);
    }
    public static void ClickCaptionX(IntPtr hwnd,OpenAnimationCapture capture){
        Focus(hwnd);Rect r;Point p=new Point();
        if(!GetClientRect(hwnd,out r)||!ClientToScreen(hwnd,ref p))throw new InvalidOperationException("No client rectangle");
        int x=p.X+r.Right-23,y=p.Y+17;
        if(GetAncestor(WindowFromPoint(new Point{X=x,Y=y}),2)!=hwnd)throw new InvalidOperationException("Caption point covered.");
        SetCursorPos(x,y);Thread.Sleep(100);mouse_event(2,0,0,0,UIntPtr.Zero);Thread.Sleep(70);capture.Mark();mouse_event(4,0,0,0,UIntPtr.Zero);
    }
    public static bool WaitRapidForeground(IntPtr hwnd,uint pid){
        var wait=Stopwatch.StartNew();
        do{
            if(Pid(hwnd)!=pid)return false;
            if(IsWindowVisible(hwnd)&&Cloak(hwnd)==0&&!IsIconic(hwnd)&&GetForegroundWindow()==hwnd)return true;
            Thread.Sleep(4);
        }while(wait.ElapsedMilliseconds<5000);
        return false;
    }
    public static bool WaitRawHiddenHeld(IntPtr hwnd,uint pid){
        var wait=Stopwatch.StartNew();
        do{
            if(Pid(hwnd)!=pid)return false;
            if(!IsWindowVisible(hwnd))return Hold(hwnd);
            Thread.Sleep(2);
        }while(wait.ElapsedMilliseconds<5000);
        return false;
    }
    public static int WaitHeldDwell(IntPtr hwnd,uint pid,int dwell,Stopwatch hidden,bool allowOwnerCloak){
        int samples=0;
        do{
            if(Pid(hwnd)!=pid||!Hold(hwnd)||GetForegroundWindow()==hwnd||
                (IsWindowVisible(hwnd)&&(!allowOwnerCloak||Cloak(hwnd)!=1||!OwnerCloak(hwnd))))
                throw new InvalidOperationException("Premature native visibility/focus or lost exact hold during closed dwell.");
            samples++;
            if(hidden.Elapsed.TotalMilliseconds>=dwell)return samples;
            Thread.Sleep(2);
        }while(true);
    }
    static bool PassiveKeysReleased(){
        return CopyKeysReleased()&&GetAsyncKeyState(0x02)>=0&&GetAsyncKeyState(0x04)>=0&&GetAsyncKeyState(0x05)>=0&&GetAsyncKeyState(0x06)>=0;
    }
    public CadenceOpen WaitCadenceForeground(IntPtr hwnd,uint pid,bool move){
        var wait=Stopwatch.StartNew();var result=new CadenceOpen();
        do{
            if(Pid(hwnd)!=pid)throw new InvalidOperationException("Exact resident PID changed.");
            bool visible=IsWindowVisible(hwnd);int cloak=Cloak(hwnd);bool held=Hold(hwnd);
            result.PollSamples++;
            if(visible&&cloak!=0)result.VisibleCloakedSamples++;
            if(visible&&cloak==0){
                if(held&&IsWindowVisible(hwnd)&&Cloak(hwnd)==0&&Hold(hwnd))
                    throw new InvalidOperationException("Native root became visible uncloaked while still held.");
                if(result.FirstUncloakedVisibleMs<0)result.FirstUncloakedVisibleMs=ElapsedSinceMark();
            }
            // The real native hold is released only after preparation. Check
            // live foreground/uncloak again at the input edge. Never use a
            // raw visibility sample from the preceding close as readiness.
            if(!held&&visible&&cloak==0&&!IsIconic(hwnd)&&GetForegroundWindow()==hwnd&&PassiveKeysReleased()){
                result.NativeReadyMs=ElapsedSinceMark();
                if(!move)return result;
                Rect r;Point p=new Point(),before,after;
                if(!GetClientRect(hwnd,out r)||!ClientToScreen(hwnd,ref p)||!GetCursorPos(out before))
                    throw new InvalidOperationException("No actual passive move geometry.");
                int x=p.X+r.Right*3/5,y=p.Y+r.Bottom*3/5;
                if(x==before.X&&y==before.Y){x=p.X+r.Right/2;y=p.Y+r.Bottom/2;}
                var target=new Point{X=x,Y=y};
                // These are read-only preconditions. If native input or
                // foreground has changed, wait for the actual new reveal,
                // not a second action or a forcibly focused HWND.
                if(GetForegroundWindow()!=hwnd||Hold(hwnd)||Cloak(hwnd)!=0||!IsWindowVisible(hwnd)||
                   GetAncestor(WindowFromPoint(target),2)!=hwnd||!PassiveKeysReleased()){
                    Thread.Sleep(2);continue;
                }
                // Reserve the sampler before moving. Capture a real desktop
                // frame immediately afterward, with a timestamp AFTER the
                // actual input. The regular worker cannot interleave a
                // previous (pre-move) bitmap or consume the reserved sample.
                lock(sampleGate){
                    if(GetForegroundWindow()!=hwnd||Hold(hwnd)||Cloak(hwnd)!=0||!IsWindowVisible(hwnd)||
                       GetAncestor(WindowFromPoint(target),2)!=hwnd||!PassiveKeysReleased())continue;
                    if(!SetCursorPos(x,y)||!GetCursorPos(out after)||after.X!=x||after.Y!=y||
                       (before.X==after.X&&before.Y==after.Y)||GetForegroundWindow()!=hwnd||
                       GetAncestor(WindowFromPoint(after),2)!=hwnd||!PassiveKeysReleased())
                        throw new InvalidOperationException("Actual single passive cursor action not verified.");
                    result.PassiveMoveMs=ElapsedSinceMark();
                    CaptureSampleLocked(true);
                }
                return result;
            }
            Thread.Sleep(2);
        }while(wait.ElapsedMilliseconds<5000);
        throw new InvalidOperationException("Exact new visible foreground/root hold release not verified.");
    }
    public static void RestoreCaption(IntPtr hwnd){
        if(GetForegroundWindow()!=hwnd||!IsZoomed(hwnd))throw new InvalidOperationException("Expected actual maximized foreground root.");
        Rect r;Point p=new Point();
        if(!GetClientRect(hwnd,out r)||!ClientToScreen(hwnd,ref p))throw new InvalidOperationException("No caption geometry.");
        ClickAt(hwnd,p.X+r.Right-69,p.Y+17);
    }
    private static bool CaptionHit(IntPtr hwnd,int x,int y){
        UIntPtr value;long packed=((long)(y&0xffff)<<16)|(uint)(x&0xffff);
        return GetAncestor(WindowFromPoint(new Point{X=x,Y=y}),2)==hwnd&&
            SendMessageTimeoutW(hwnd,0x84,IntPtr.Zero,new IntPtr(packed),3,1000,out value)!=IntPtr.Zero&&value.ToUInt64()==2;
    }
    public static bool ClientStripsUncovered(IntPtr hwnd,int left,int top,int right,int bottom){
        Rect c=ClientScreenBounds(hwnd);int w=c.Right-c.Left,h=c.Bottom-c.Top;
        if(c.Left<left||c.Top<top||c.Right>right||c.Bottom>bottom||w<400||h<250)return false;
        foreach(int n in new int[]{2,4,6}){
            int x=c.Left+w*n/8,y=c.Top+h*n/8;
            foreach(Point p in new Point[]{new Point{X=c.Left+4,Y=y},new Point{X=c.Right-4,Y=y},new Point{X=x,Y=c.Top+4},new Point{X=x,Y=c.Bottom-4}})
                if(GetAncestor(WindowFromPoint(p),2)!=hwnd)return false;
        }
        return true;
    }
    public static void PlaceNormalByCaptionDrag(IntPtr hwnd,int left,int top,int right,int bottom){
        if(IsZoomed(hwnd)||IsIconic(hwnd)||GetForegroundWindow()!=hwnd||!PassiveKeysReleased())
            throw new InvalidOperationException("Expected actual normal foreground fixture before caption drag.");
        Rect b=Bounds(hwnd),c=ClientScreenBounds(hwnd);int w=b.Right-b.Left,h=b.Bottom-b.Top;
        if(w+24>right-left||h+24>bottom-top)throw new InvalidOperationException("Normal fixture cannot fit its actual work area.");
        int dx=left+(right-left-w)/2-b.Left,dy=top+(bottom-top-h)/2-b.Top;
        if(dx==0&&dy==0)dx=12;
        int y=c.Top+17,x=0;bool found=false;
        // Only a real HTCAPTION blank area can begin the single physical drag.
        for(int pct=40;pct<=78;pct+=4){int px=c.Left+(c.Right-c.Left)*pct/100;if(CaptionHit(hwnd,px,y)){x=px;found=true;break;}}
        if(!found||!SetCursorPos(x,y))throw new InvalidOperationException("No actual native caption drag point found.");
        Thread.Sleep(100);Point pos;
        if(!GetCursorPos(out pos)||pos.X!=x||pos.Y!=y||GetForegroundWindow()!=hwnd||!CaptionHit(hwnd,x,y)||!PassiveKeysReleased())
            throw new InvalidOperationException("Actual caption drag point changed before mouse-down.");
        mouse_event(2,0,0,0,UIntPtr.Zero);
        try{Thread.Sleep(90);for(int i=1;i<=6;i++){if(!SetCursorPos(x+dx*i/6,y+dy*i/6))throw new InvalidOperationException("Native caption drag move failed.");Thread.Sleep(30);}}
        finally{mouse_event(4,0,0,0,UIntPtr.Zero);}
        var watch=Stopwatch.StartNew();
        do{
            Rect a=Bounds(hwnd);
            if(!IsZoomed(hwnd)&&!IsIconic(hwnd)&&GetForegroundWindow()==hwnd&&PassiveKeysReleased()&&
               a.Right-a.Left==w&&a.Bottom-a.Top==h&&(a.Left!=b.Left||a.Top!=b.Top)&&
               a.Left>=left&&a.Top>=top&&a.Right<=right&&a.Bottom<=bottom&&ClientStripsUncovered(hwnd,left,top,right,bottom))return;
            Thread.Sleep(50);
        }while(watch.ElapsedMilliseconds<3000);
        throw new InvalidOperationException("Normal root did not physically move to a fully visible same-size work-area rectangle.");
    }
    public static OpeningLogSnapshot ReadOpeningSnapshot(string path){
        // Diagnostic logging may continue indefinitely. Read precisely the
        // file length observed on open, never a live tail to a moving EOF.
        using(var stream=new System.IO.FileStream(path,System.IO.FileMode.Open,System.IO.FileAccess.Read,System.IO.FileShare.ReadWrite|System.IO.FileShare.Delete)){
            long len=stream.Length;const int MaxBytes=64*1024*1024;
            if(len>MaxBytes)throw new InvalidOperationException("Opening diagnostic snapshot exceeds bounded 64MiB proof budget.");
            byte[] bytes=new byte[(int)len];int offset=0;var watch=Stopwatch.StartNew();
            while(offset<bytes.Length){int got=stream.Read(bytes,offset,Math.Min(64*1024,bytes.Length-offset));if(got<=0)throw new InvalidOperationException("Opening diagnostic snapshot truncated.");offset+=got;if(watch.ElapsedMilliseconds>3000)throw new InvalidOperationException("Opening diagnostic snapshot read exceeded 3s.");}
            // A partial line at the fixed endpoint is deliberately ignored;
            // the next bounded snapshot can capture its complete record.
            var lines=new List<string>();int start=0;
            for(int i=0;i<bytes.Length;i++){
                if((i&0xfffff)==0&&watch.ElapsedMilliseconds>5000)throw new InvalidOperationException("Opening diagnostic snapshot filtering exceeded 5s.");
                if(bytes[i]!=10)continue;
                var line=Encoding.UTF8.GetString(bytes,start,i-start).TrimEnd('\r');
                if(line.Contains("[OPENING]")||line.Contains("[OWNER-CLOAK]"))lines.Add(line);
                start=i+1;
            }
            return new OpeningLogSnapshot{Bytes=len,AtEpochMs=(long)(DateTime.UtcNow-new DateTime(1970,1,1,0,0,0,DateTimeKind.Utc)).TotalMilliseconds,Lines=lines.ToArray()};
        }
    }
    public static void QuickClickCaptionX(IntPtr hwnd){
        // Actual input edge for a rapid reopen/close. Do not precede it with
        // the normal deliberate 100ms hover or 70ms press dwell.
        if(GetForegroundWindow()!=hwnd)throw new InvalidOperationException("Rapid close target not foreground.");
        Rect r;Point p=new Point();
        if(!GetClientRect(hwnd,out r)||!ClientToScreen(hwnd,ref p))throw new InvalidOperationException("No rapid-close client rectangle.");
        int x=p.X+r.Right-23,y=p.Y+17;
        if(GetAncestor(WindowFromPoint(new Point{X=x,Y=y}),2)!=hwnd)throw new InvalidOperationException("Rapid close point covered.");
        if(!SetCursorPos(x,y))throw new InvalidOperationException("Rapid pointer position failed.");
        Point actual;if(!GetCursorPos(out actual)||actual.X!=x||actual.Y!=y||GetForegroundWindow()!=hwnd||GetAncestor(WindowFromPoint(actual),2)!=hwnd||!CopyKeysReleased())
            throw new InvalidOperationException("Rapid physical X target changed.");
        mouse_event(2,0,0,0,UIntPtr.Zero);Thread.Sleep(12);mouse_event(4,0,0,0,UIntPtr.Zero);
    }
    public static void DoubleClickShortcut(IntPtr hwnd,int x,int y,OpenAnimationCapture capture){
        Focus(hwnd);
        if(GetAncestor(WindowFromPoint(new Point{X=x,Y=y}),2)!=hwnd)throw new InvalidOperationException("Shortcut point covered.");
        SetCursorPos(x,y);Thread.Sleep(80);capture.Mark();
        mouse_event(2,0,0,0,UIntPtr.Zero);Thread.Sleep(35);mouse_event(4,0,0,0,UIntPtr.Zero);
        Thread.Sleep(65);mouse_event(2,0,0,0,UIntPtr.Zero);Thread.Sleep(35);mouse_event(4,0,0,0,UIntPtr.Zero);
    }
    public static void SaveBackground(string path,int left,int top,int width,int height){
        using(var b=new Bitmap(width,height,System.Drawing.Imaging.PixelFormat.Format32bppArgb)){
            using(var g=Graphics.FromImage(b))g.CopyFromScreen(left,top,0,0,b.Size);
            b.Save(path);
        }
    }
    public static double BackgroundMatch(string path,int left,int top,int width,int height){
        using(var a=new Bitmap(path))using(var b=new Bitmap(width,height,System.Drawing.Imaging.PixelFormat.Format32bppArgb)){
            using(var g=Graphics.FromImage(b))g.CopyFromScreen(left,top,0,0,b.Size);
            int count=0,match=0;
            for(int y=24;y<height-60;y+=20)for(int x=24;x<width-24;x+=20){
                count++;if(Dist(a.GetPixel(x,y).ToArgb(),b.GetPixel(x,y).ToArgb())<=50)match++;
            }
            return (double)match/count;
        }
    }
    public static double SettledMatch(string first,string second){
        using(var a=new Bitmap(first))using(var b=new Bitmap(second)){
            if(a.Size!=b.Size)throw new InvalidOperationException("Incomparable settled screen geometry.");
            int count=0,match=0;
            // The same fixture, view and 96dpi client: exclude taskbar and edge
            // pixels. Tolerate focus/selection/text changes, not a dim root.
            for(int y=48;y<a.Height-72;y+=20)for(int x=36;x<a.Width-36;x+=20){
                count++;if(Dist(a.GetPixel(x,y).ToArgb(),b.GetPixel(x,y).ToArgb())<=45)match++;
            }
            return (double)match/count;
        }
    }
    readonly int width,height,left,top;
    readonly string destination,stage;
    readonly object sampleGate=new object();
    readonly List<Frame> frames=new List<Frame>();
    readonly List<Bitmap> savedFrames=new List<Bitmap>();
    readonly List<double> savedTimes=new List<double>();
    readonly List<Frame> savedNativeFrames=new List<Frame>();
    volatile int observedRootPid;
    IntPtr observedRoot;
    Rect observedBeforeBounds,observedBeforeClient;uint observedBeforeDpi;
    public void ObserveRoot(int pid,IntPtr hwnd){
        if(hwnd!=IntPtr.Zero){observedBeforeBounds=Bounds(hwnd);observedBeforeClient=ClientScreenBounds(hwnd);observedBeforeDpi=GetDpiForWindow(hwnd);}
        Interlocked.Exchange(ref observedRoot,hwnd);observedRootPid=pid;
    }
    private void ObserveRootGeometry(Frame f){
        int pid=observedRootPid;if(pid<=0)return;
        IntPtr h=Interlocked.CompareExchange(ref observedRoot,IntPtr.Zero,IntPtr.Zero);
        if(h==IntPtr.Zero){h=Find((uint)pid,"BD Explorer",null,true);if(h!=IntPtr.Zero)Interlocked.Exchange(ref observedRoot,h);}
        if(h==IntPtr.Zero||Pid(h)!=(uint)pid)return;
        double probeStart=watch.Elapsed.TotalMilliseconds;
        bool cadence=stage.StartsWith("bd-cadence-");bool held=cadence&&Hold(h);
        bool visible=IsWindowVisible(h);int cloak=Cloak(h);bool iconic=IsIconic(h);
        if(cadence){
            // Timestamp native observation separately from expensive GDI capture.
            // A transition crossing the queries is not a stable held/visible
            // sample; require the same state on both sides of the snapshot.
            bool foreground=GetForegroundWindow()==h;bool owner=OwnerCloak(h);
            f.Native=new NativeSample{Ms=probeStart,EndMs=watch.Elapsed.TotalMilliseconds,Hwnd=h.ToInt64(),Visible=visible&&IsWindowVisible(h),Cloaked=cloak,Iconic=iconic,Held=held&&Hold(h),Foreground=foreground,OwnerCloak=owner&&OwnerCloak(h)};
            if(f.Native.OwnerCloak&&f.Native.Visible&&cloak==1){
                Rect client=ClientScreenBounds(h);f.Native.OwnerGeometry=SameRect(Bounds(h),observedBeforeBounds)&&SameRect(client,observedBeforeClient)&&GetDpiForWindow(h)==observedBeforeDpi;
                int count=0,match=0;for(int i=0;i<points.Count;i++){int px=left+points[i].X,py=top+points[i].Y;if(px<client.Left+8||px>=client.Right-8||py<client.Top+8||py>=client.Bottom-8)continue;count++;if(Dist(f.Pixels[i],original[i])<=45)match++;}
                f.Native.OwnerRoiBackgroundMatch=count>0?(double)match/count:-1;
            }
            if(held&&!visible&&beforeClosePixels!=null){int total=0,bg=0,mix=0;for(int i=0;i<points.Count;i++){if(Dist(beforeClosePixels[i],original[i])<=65)continue;total++;if(Dist(f.Pixels[i],original[i])<=45)bg++;if(Dist(f.Pixels[i],beforeClosePixels[i])>30&&Dist(f.Pixels[i],original[i])>30&&CoherentMix(original[i],beforeClosePixels[i],f.Pixels[i]))mix++;}if(total>20){f.Native.CloseBackgroundFraction=(double)bg/total;f.Native.CloseMixedFraction=(double)mix/total;}}
            f.Native.EndMs=watch.Elapsed.TotalMilliseconds;
        }
        if(!visible||cloak!=0||iconic)return;
        try{f.RootBounds=Bounds(h);f.ClientBounds=ClientScreenBounds(h);f.RootHwnd=h.ToInt64();f.RootUncloaked=true;}
        catch(InvalidOperationException){}
    }
    public long MarkEpochMs(){return (long)(markUtc-new DateTime(1970,1,1,0,0,0,DateTimeKind.Utc)).TotalMilliseconds;}
    readonly List<Point> points=new List<Point>();
    readonly Stopwatch watch=new Stopwatch();
    readonly Thread worker;
    readonly int[] original;
    readonly int[] beforeClosePixels;
    bool ownerProofShot;
    Exception error;
    volatile bool running=true;
    double markMs;
    DateTime markUtc;
    volatile bool marked;
    int excludedPid=-1, launcherPid;
    double launcherObservedMs=-1,launcherCreatedMs=-1;
    public void ObserveLauncher(int excludedPid){this.excludedPid=excludedPid;}
    private void TryObserveLauncher(double t){
        if(!marked||excludedPid<0||launcherPid!=0)return;
        foreach(var p in Process.GetProcessesByName("mtt-file-manager"))using(p){
            if(p.Id==excludedPid)continue;
            try{
                double created=(p.StartTime.ToUniversalTime()-markUtc).TotalMilliseconds;
                // Exclude stale unrelated same-image helpers, and process IDs
                // that ended before this physical shortcut invocation.
                if(created < -10)continue;
                launcherPid=p.Id;launcherObservedMs=t-markMs;launcherCreatedMs=created;break;
            }catch(InvalidOperationException){}catch(System.ComponentModel.Win32Exception){}
        }
    }
    int saved=0;
    public OpenAnimationCapture(string destination,string stage,int left,int top,int width,int height)
        : this(destination,stage,left,top,width,height,null){}
    public OpenAnimationCapture(string destination,string stage,int left,int top,int width,int height,string referenceBackground){
        this.destination=destination;this.stage=stage;this.left=left;this.top=top;this.width=width;this.height=height;
        // Exclude taskbar and screen border. Stable points throughout the desktop
        // distinguish native opacity, shrinking/expanding rectangles, and jumps.
        for(int y=24;y<height-60;y+=20)for(int x=24;x<width-24;x+=20)points.Add(new Point{X=x,Y=y});
        if(String.IsNullOrEmpty(referenceBackground)){
            using(var before=Capture()){original=Read(before);before.Save(System.IO.Path.Combine(destination,stage+"-before.png"));}
        }else{
            // The rapid test starts before X, so a native close snapshot may
            // overlap reopening. Compare with the previously captured real
            // stable desktop, not a transient old-close picture.
            using(var baseline=new Bitmap(referenceBackground)){
                if(baseline.Width!=width||baseline.Height!=height)throw new InvalidOperationException("Bad desktop reference geometry.");
                original=Read(baseline);baseline.Save(System.IO.Path.Combine(destination,stage+"-before.png"));
            }
            using(var actual=Capture()){beforeClosePixels=Read(actual);actual.Save(System.IO.Path.Combine(destination,stage+"-before-close.png"));}
        }
        watch.Start();worker=new Thread(Run);worker.IsBackground=true;worker.Start();
    }
    private Bitmap Capture(){
        var b=new Bitmap(width,height,System.Drawing.Imaging.PixelFormat.Format32bppArgb);
        using(var g=Graphics.FromImage(b))g.CopyFromScreen(left,top,0,0,b.Size);
        return b;
    }
    private int[] Read(Bitmap b){
        var data=b.LockBits(new Rectangle(0,0,width,height),System.Drawing.Imaging.ImageLockMode.ReadOnly,System.Drawing.Imaging.PixelFormat.Format32bppArgb);
        try{
            int[] result=new int[points.Count];
            for(int i=0;i<points.Count;i++)result[i]=Marshal.ReadInt32(data.Scan0,points[i].Y*data.Stride+points[i].X*4);
            return result;
        }finally{b.UnlockBits(data);}
    }
    private static int Dist(int a,int b){
        return Math.Abs((a&255)-(b&255))+Math.Abs(((a>>8)&255)-((b>>8)&255))+Math.Abs(((a>>16)&255)-((b>>16)&255));
    }
    // A true opacity transition moves samples toward their actual final
    // colors, not to an unrelated solid black client. Allow compositing color
    // differences rather than demanding a synthetic exact RGB interpolation.
    private static bool CoherentMix(int from,int to,int pixel){
        double dot=0,norm=0;
        for(int c=0;c<24;c+=8){double a=(from>>c)&255,b=(to>>c)&255,x=(pixel>>c)&255;double d=b-a;dot+=(x-a)*d;norm+=d*d;}
        if(norm<200)return false;
        double alpha=dot/norm;
        if(alpha<0.12 || alpha>0.92)return false;
        double residual=0;
        for(int c=0;c<24;c+=8){double a=(from>>c)&255,b=(to>>c)&255,x=(pixel>>c)&255;residual+=Math.Abs(x-(a+alpha*(b-a)));}
        return residual<=42;
    }
    // A darkening desktop can resemble a dark final app on individual pixels.
    // Real app content also creates the *final* spatial contrast where the
    // underlying desktop had nearly identical neighboring colors. A black
    // overlay cannot create those file/text/icon edges. Keep the original
    // strict blank-frame detector, and use these spatial witnesses for onset
    // and coherent-motion proof instead of mistaking darkening for content.
    private static bool SpatialMatch(int a,int b,int fa,int fb,int x,int y){
        double dot=0,norm=0;
        for(int c=0;c<24;c+=8){
            double original=((a>>c)&255)-((b>>c)&255);
            double final=((fa>>c)&255)-((fb>>c)&255);
            double actual=((x>>c)&255)-((y>>c)&255);
            double d=final-original;dot+=(actual-original)*d;norm+=d*d;
        }
        if(norm<200)return false;
        double alpha=dot/norm;if(alpha<0.18||alpha>1.15)return false;
        double residual=0;
        for(int c=0;c<24;c+=8){
            double original=((a>>c)&255)-((b>>c)&255);
            double final=((fa>>c)&255)-((fb>>c)&255);
            double actual=((x>>c)&255)-((y>>c)&255);
            residual+=Math.Abs(actual-original-alpha*(final-original));
        }
        return residual<=40;
    }
    // Caller holds sampleGate. Timestamp acquisition, not encoding or
    // analysis. All pixels come from the same real GDI desktop capture.
    private double CaptureSampleLocked(bool actualPostMove){
        double t=watch.Elapsed.TotalMilliseconds;
        using(var b=Capture()){
            var pix=Read(b);var f=new Frame{Ms=t,Pixels=pix};ObserveRootGeometry(f);frames.Add(f);
            if(!marked&&!ownerProofShot&&f.Native!=null&&f.Native.Visible&&f.Native.OwnerCloak&&f.Native.Cloaked==1){b.Save(System.IO.Path.Combine(destination,stage+"-owner-cloaked.png"));ownerProofShot=true;}
            if(marked&&t>=markMs&&(actualPostMove||saved<(stage.StartsWith("bd-cadence-")?24:16))){
                int changes=0;for(int i=0;i<pix.Length;i++)if(Dist(pix[i],original[i])>60)changes++;
                if(actualPostMove||changes>Math.Max(8,pix.Length/30)){
                    // The one explicit post-input sample has a reserved
                    // additional slot, even when prior captures filled the cap.
                    savedFrames.Add((Bitmap)b.Clone());savedTimes.Add(t);savedNativeFrames.Add(f);saved++;
                }
            }
        }
        return t;
    }
    private void Run(){
        try{
            SetThreadDpiAwarenessContext(new IntPtr(-4));
            while(running){
                double t;
                lock(sampleGate){t=CaptureSampleLocked(false);}
                try{TryObserveLauncher(t);}catch(System.ComponentModel.Win32Exception){}catch(InvalidOperationException){}
                Thread.Sleep(4);
            }
        }catch(Exception e){error=e;running=false;}
    }
    public void Mark(){markUtc=DateTime.UtcNow;markMs=watch.Elapsed.TotalMilliseconds;marked=true;}
    public double ElapsedSinceMark(){return watch.Elapsed.TotalMilliseconds-markMs;}
    public double CreatedSinceMark(DateTime created){return (created.ToUniversalTime()-markUtc).TotalMilliseconds;}
    private sealed class ProjectedRegion {public double Alpha,Baseline;public int Count;}
    private static ProjectedRegion ProjectRegion(Bitmap original,Bitmap final,Bitmap actual,int x0,int y0,int x1,int y1,int dx,int dy){
        var values=new List<double>();int baseline=0;
        for(int y=y0;y<y1;y+=dy)for(int x=x0;x<x1;x+=dx){
            Color a=original.GetPixel(x,y),b=final.GetPixel(x,y),q=actual.GetPixel(x,y);
            double r=b.R-a.R,g=b.G-a.G,c=b.B-a.B,norm=r*r+g*g+c*c;
            if(norm<2500)continue;
            double alpha=((q.R-a.R)*r+(q.G-a.G)*g+(q.B-a.B)*c)/norm;
            values.Add(alpha);
            if(Dist(q.ToArgb(),a.ToArgb())<=45)baseline++;
        }
        if(values.Count<10)return new ProjectedRegion{Alpha=Double.NaN,Count=values.Count};
        values.Sort();return new ProjectedRegion{Alpha=values[values.Count/2],Baseline=(double)baseline/values.Count,Count=values.Count};
    }
    private int CountScaledStructure(Bitmap original,Bitmap final,Bitmap actual,List<int[]> pairs,int x,int y,int w,int h,double alpha){
        if(Double.IsNaN(alpha)||alpha<.15||alpha>.92)return 0;
        // The approved native C curves couple scale = .95 + .05*alpha.
        // Test actual visible text/icon contrast at the transformed points,
        // not just a gray rectangle with four desktop corners.
        double cx=x+w*.5,cy=y+h*.5,scale=.95+.05*alpha;
        int matches=0;
        foreach(var pair in pairs){
            Point a=points[pair[0]],b=points[pair[1]];
            if(a.X<x||a.X>=x+w||a.Y<y||a.Y>=y+h||b.X<x||b.X>=x+w||b.Y<y||b.Y>=y+h)continue;
            int ax=(int)Math.Round(cx+(a.X-cx)*scale),ay=(int)Math.Round(cy+(a.Y-cy)*scale);
            int bx=(int)Math.Round(cx+(b.X-cx)*scale),by=(int)Math.Round(cy+(b.Y-cy)*scale);
            if(SpatialMatch(original.GetPixel(ax,ay).ToArgb(),original.GetPixel(bx,by).ToArgb(),
                final.GetPixel(a.X,a.Y).ToArgb(),final.GetPixel(b.X,b.Y).ToArgb(),
                actual.GetPixel(ax,ay).ToArgb(),actual.GetPixel(bx,by).ToArgb()))matches++;
        }
        return matches;
    }
    private void AnalyzeCentered(Result result,List<int[]> pairs){
        IntPtr root=Interlocked.CompareExchange(ref observedRoot,IntPtr.Zero,IntPtr.Zero);
        if(root==IntPtr.Zero||Pid(root)!=(uint)observedRootPid)return;
        Rect bounds=Bounds(root),client=ClientScreenBounds(root);
        result.ObservedRootHwnd=root.ToInt64();
        foreach(var f in frames)if(f.Ms>=markMs&&f.RootUncloaked){
            result.VisibleRootSamples++;
            if(f.RootHwnd!=root.ToInt64()||!SameRect(f.RootBounds,bounds)||!SameRect(f.ClientBounds,client))result.VisibleRootGeometryChanges++;
        }
        int x=client.Left-left,y=client.Top-top,w=client.Right-client.Left,h=client.Bottom-client.Top;
        // The actual maximized or restored synthetic fixture must cover the
        // measured real client.
        // Never infer visual scale from an HWND rectangle or a black band.
        if(x<0||y<0||x+w>width||y+h>height||w<400||h<250)throw new InvalidOperationException("Actual client outside pixel proof area.");
        var observations=new List<CenteredSample>();
        using(var original=new Bitmap(System.IO.Path.Combine(destination,stage+"-before.png")))
        using(var final=new Bitmap(System.IO.Path.Combine(destination,stage+"-steady.png"))){
            for(int i=0;i<savedNativeFrames.Count;i++){
                Frame f=savedNativeFrames[i];
                double elapsed=f.Ms-markMs;
                string name=stage+"-frame-"+i.ToString("D2")+"-"+Math.Round(elapsed).ToString("00000")+"ms.png";
                using(var actual=new Bitmap(System.IO.Path.Combine(destination,name))){
                    var center=ProjectRegion(original,final,actual,x+w*44/100,y+h*57/100,x+w*68/100,y+h*83/100,8,8);
                    // At late intermediate scale, a fixed 7-pixel strip
                    // crosses the moving window edge. For actual cadence
                    // captures sample only pixels predicted OUTSIDE the
                    // approved geometry, using the measured center alpha.
                    // An inset too narrow to witness remains insufficient.
                    int edgeX=7,edgeY=7,near=2,step=2,along=10;
                    if(stage.StartsWith("bd-cadence-")&&!Double.IsNaN(center.Alpha)&&center.Alpha>.15&&center.Alpha<.92){
                        double inset=(1-(.95+.05*center.Alpha))*.5;
                        edgeX=Math.Min(7,(int)Math.Floor(w*inset));
                        edgeY=Math.Min(7,(int)Math.Floor(h*inset));
                        near=1;step=1;along=5;
                    }
                    var le=ProjectRegion(original,final,actual,x+near,y+h/8,x+edgeX,y+h*7/8,step,along);
                    var ri=ProjectRegion(original,final,actual,x+w-edgeX,y+h/8,x+w-near,y+h*7/8,step,along);
                    var to=ProjectRegion(original,final,actual,x+w/10,y+near,x+w*9/10,y+edgeY,along,step);
                    var bo=ProjectRegion(original,final,actual,x+w/10,y+h-edgeY,x+w*9/10,y+h-near,along,step);
                    double edges=Math.Max(Math.Max(le.Alpha,ri.Alpha),Math.Max(to.Alpha,bo.Alpha));
                    double minBase=Math.Min(Math.Min(le.Baseline,ri.Baseline),Math.Min(to.Baseline,bo.Baseline));
                    bool geometry=f.RootUncloaked&&f.RootHwnd==root.ToInt64()&&SameRect(f.RootBounds,bounds)&&SameRect(f.ClientBounds,client);
                    // Real center color moves toward actual final UI, while all
                    // four outer strips still show the actual prior desktop.
                    // A full-size fade or black shrink overlay cannot pass.
                    int scaledStructure=CountScaledStructure(original,final,actual,pairs,x,y,w,h,center.Alpha);
                    bool centered=geometry&&center.Alpha>.15&&center.Alpha<.92&&edges<.18&&center.Alpha-edges>.12&&minBase>=.65
                        &&scaledStructure>=Math.Max(3,pairs.Count*.15);
                    // Preserve the color/black/final gates on the SAME
                    // actual capture even for the cadence 3-edge witness.
                    Sample sample=Array.Find(result.Samples,v=>v.Ms==elapsed);
                    if(sample==null)throw new InvalidOperationException("Missing matching actual centered-frame sample.");
                    bool colors=sample.CoherentMixed>=sample.DiscriminatingPixels*.15
                        &&sample.Black<sample.DiscriminatingPixels*.90&&sample.Final<sample.DiscriminatingPixels*.90;
                    if(centered){
                        centered=colors;
                        if(centered){
                            sample.CenteredCoherent=true;
                            result.CenteredOpeningFrames++;
                            if(!sample.FixedCoordinateCoherent)result.CoherentOpeningFrames++;
                            if(result.FirstNonblankContentMs<0||elapsed<result.FirstNonblankContentMs)
                                result.FirstNonblankContentMs=elapsed;
                        }
                    }
                    observations.Add(new CenteredSample{Ms=elapsed,CenterAlpha=center.Alpha,LeftAlpha=le.Alpha,RightAlpha=ri.Alpha,TopAlpha=to.Alpha,BottomAlpha=bo.Alpha,MinimumEdgeBaseline=minBase,LeftBaseline=le.Baseline,RightBaseline=ri.Baseline,TopBaseline=to.Baseline,BottomBaseline=bo.Baseline,Centered=centered,ExactRootGeometry=geometry,ColorGates=colors,ScaledActualStructure=scaledStructure,StructureWitnesses=pairs.Count,Image=name});
                }
            }
        }
        result.CenteredSamples=observations.ToArray();
    }
    public Result Stop(double nativeMs){return StopInternal(nativeMs,false);}
    public Result StopCycle(double nativeMs){return StopInternal(nativeMs,true);}
    private Result StopInternal(double nativeMs,bool allowSame){
        running=false;if(!worker.Join(5000))throw new InvalidOperationException("Desktop sampler did not stop.");
        if(error!=null)throw new InvalidOperationException("Desktop sampler failed.",error);
        for(int i=0;i<savedFrames.Count;i++){
            using(var b=savedFrames[i]) b.Save(System.IO.Path.Combine(destination,stage+"-frame-"+i.ToString("D2")+"-"+Math.Round(savedTimes[i]-markMs).ToString("00000")+"ms.png"));
        }
        savedFrames.Clear();
        int[] final;
        using(var b=Capture()){b.Save(System.IO.Path.Combine(destination,stage+"-steady.png"));final=Read(b);}
        var mask=new List<int>();for(int i=0;i<original.Length;i++)if(Dist(original[i],final[i])>80)mask.Add(i);
        if(mask.Count<30){
            if(allowSame)return new Result{Stage=stage,NativeCallMs=nativeMs,DiscriminatingPixels=mask.Count,LauncherPid=launcherPid,LauncherObservedMs=launcherObservedMs,LauncherCreatedMs=launcherCreatedMs};
            throw new InvalidOperationException("Before/after display distinguishable at fewer than 30 sample points.");
        }
        var pairs=new List<int[]>();
        int columns=0;while(columns<points.Count&&points[columns].Y==points[0].Y)columns++;
        for(int i=0;i<points.Count;i++){
            foreach(int step in new int[]{1,columns}){
                int j=i+step;if(j>=points.Count)continue;
                if(step==1&&points[i].Y!=points[j].Y)continue;
                if(Dist(original[i],original[j])<=15&&Dist(final[i],final[j])>=90)pairs.Add(new int[]{i,j});
            }
        }
        bool appOpening=!allowSame && stage.StartsWith("bd-") && !stage.StartsWith("bd-hide") && !stage.Contains("-hide");
        if(appOpening&&pairs.Count<20)throw new InvalidOperationException("Actual app fixture has fewer than 20 spatial content witnesses.");
        var observations=new List<Sample>();var gaps=new List<double>();
        var result=new Result{Stage=stage,MarkEpochMs=(long)(markUtc-new DateTime(1970,1,1,0,0,0,DateTimeKind.Utc)).TotalMilliseconds,NativeCallMs=nativeMs,DiscriminatingPixels=mask.Count,StructureWitnesses=pairs.Count,LauncherPid=launcherPid,LauncherObservedMs=launcherObservedMs,LauncherCreatedMs=launcherCreatedMs};
        double previous=-1;
        foreach(var f in frames){
            double elapsed=f.Ms-markMs;if(elapsed<0)continue;
            if(previous>=0)gaps.Add(elapsed-previous);previous=elapsed;
            var sample=new Sample{Ms=elapsed,DiscriminatingPixels=mask.Count};
            foreach(int index in mask){
                int baseDistance=Dist(f.Pixels[index],original[index]),finalDistance=Dist(f.Pixels[index],final[index]);
                if(baseDistance>45)sample.Changed++;
                if(finalDistance<=30)sample.Final++;
                if(baseDistance>45&&finalDistance>30)sample.Intermediate++;
                int pix=f.Pixels[index];
                if(((pix>>16)&255)<10&&((pix>>8)&255)<10&&(pix&255)<10)sample.Black++;
                if(CoherentMix(original[index],final[index],pix))sample.CoherentMixed++;
            }
            if(result.MarkToFirstChangedMs<0 && sample.Changed>=Math.Max(3,mask.Count/20))result.MarkToFirstChangedMs=elapsed;
            if(sample.Changed>=mask.Count*.05 && sample.Black>=mask.Count*.90 && sample.Final<mask.Count*.10)result.BlankChangedFrames++;
            foreach(var pair in pairs){
                int i=pair[0],j=pair[1];
                if(SpatialMatch(original[i],original[j],final[i],final[j],f.Pixels[i],f.Pixels[j]))sample.ActualStructure++;
            }
            bool actualStructure=!appOpening||sample.ActualStructure>=Math.Max(3,pairs.Count*.15);
            if(actualStructure && sample.CoherentMixed>=mask.Count*.15 && sample.Black<mask.Count*.90 && sample.Final<mask.Count*.90){
                sample.FixedCoordinateCoherent=true;result.FixedCoordinateCoherentFrames++;result.CoherentOpeningFrames++;
            }
            if(result.FirstNonblankContentMs<0 && actualStructure && sample.Black<mask.Count*.90 && (sample.CoherentMixed>=mask.Count*.15 || sample.Final>=mask.Count*.10))result.FirstNonblankContentMs=elapsed;
            if(result.MarkToFirstNearFinalMs<0 && sample.Final>=mask.Count*.90)result.MarkToFirstNearFinalMs=elapsed;
            if(result.MarkToFirstNearFinalMs<0 && sample.Changed>=mask.Count*.05 && sample.Final<mask.Count*.90)result.TransitionalFrames++;
            observations.Add(sample);
        }
        if(gaps.Count>0){gaps.Sort();result.MedianIntervalMs=gaps[gaps.Count/2];}
        result.Samples=observations.ToArray();
        if(stage.StartsWith("bd-cadence-")){
            var native=new List<NativeSample>();foreach(var f in frames){if(f.Native!=null){f.Native.Ms-=markMs;f.Native.EndMs-=markMs;native.Add(f.Native);}}
            result.NativeSamples=native.ToArray();
        }
        if(appOpening)AnalyzeCentered(result,pairs);return result;
    }
    public void Cancel(){running=false;if(worker.Join(5000))foreach(var b in savedFrames)b.Dispose();}
}
'@
$null=[OpenAnimationCapture]::SetThreadDpiAwarenessContext([IntPtr](-4))
if(-not [OpenAnimationCapture]::DwmEnabled()){throw 'DWM composition unavailable; native control cannot be tested.'}
$desktop=[Windows.Forms.Screen]::PrimaryScreen.Bounds
$out=New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE 'opening-animation-proof') -Force
$apps=@(Get-ChildItem -LiteralPath $Candidate -Recurse -Filter mtt-file-manager.exe -File)
if($apps.Count -ne 1){throw 'Expected exact candidate binary.'}
$exe=$apps[0].FullName
$hash=(Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
if($hash -ine $ExpectedSha256){throw 'Wrong exact release candidate.'}
$profile=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager'
$state=Join-Path $profile 'state\app_state.db'
if(Test-Path -LiteralPath $state){throw 'Expected new disposable profile.'}
$original=[OpenAnimationCapture]::ReadSettings()
$results=[ordered]@{CandidateSHA256=$hash;OS=(Get-CimInstance Win32_OperatingSystem).Caption;Desktop=$desktop.ToString();OriginalSettings=$original;SettingsRestored=$false;Cases=[Collections.Generic.List[object]]::new();InputChecks=[Collections.Generic.List[object]]::new();Windows=[Collections.Generic.List[object]]::new();Invocation=[Collections.Generic.List[object]]::new();Hide=[Collections.Generic.List[object]]::new();Error=$null}
$fixture=New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ('BDOpenFixture-'+[Guid]::NewGuid().ToString('N').Substring(0,8)))
foreach($i in 0..7){[IO.File]::WriteAllText((Join-Path $fixture.FullName ('OpenProof-{0:D2}.txt' -f $i)),'Synthetic proof.')}
# Copy the actual installed shortcut into the disposable fixture to exercise
# Explorer's real double-click Shell launch, without changing the OS taskbar.
$shortcut=@(Get-ChildItem -LiteralPath ([Environment]::GetFolderPath('CommonPrograms')) -Recurse -File -Filter 'BD Explorer.lnk')
if($shortcut.Count -ne 1){throw 'Expected a unique actual installed BD Explorer shortcut.'}
$shell=New-Object -ComObject WScript.Shell
$link=$shell.CreateShortcut($shortcut[0].FullName)
if($link.TargetPath -ine $exe -or $link.Arguments){throw 'Installed shortcut target does not match exact candidate.'}
$copiedLink=Join-Path $fixture.FullName 'BD-Open-Shortcut.lnk'
Copy-Item -LiteralPath $shortcut[0].FullName -Destination $copiedLink
if((Get-FileHash -LiteralPath $copiedLink -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $shortcut[0].FullName -Algorithm SHA256).Hash){throw 'Installed shortcut byte copy failed.'}
$results['Shortcut']=[ordered]@{TargetVerified=$true;CopySha256=(Get-FileHash $copiedLink).Hash;Arguments=$link.Arguments;PhysicalClick=$false}
$explorer=[IntPtr]::Zero;$appWindow=[IntPtr]::Zero;$app=$null;$capture=$null
$background=Join-Path $out.FullName 'desktop-reference.png'
function Save-Background([string]$name){
    $script:background=Join-Path $out.FullName $name
    [OpenAnimationCapture]::SaveBackground($script:background,$desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height)
}
function Wait-Background([string]$stage){
    $clock=[Diagnostics.Stopwatch]::StartNew();$stable=0;$min=1.0
    do{
        $match=[OpenAnimationCapture]::BackgroundMatch($script:background,$desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height)
        # Taskbar and focus/selection colors can legitimately change. Require
        # the desktop instead of the app at >=90% of spatial samples for six
        # consecutive captures (~600 ms), not just IsWindowVisible=false.
        if($match -ge 0.90){$stable++;$min=[math]::Min($min,$match)}else{$stable=0;$min=1.0}
        if($stable -ge 6){return [pscustomobject]@{StableMatch=$min;Ms=$clock.Elapsed.TotalMilliseconds}}
        Start-Sleep -Milliseconds 100
    }while($clock.Elapsed.TotalSeconds -lt 12)
    throw "Visual desktop baseline not stable: $stage (last match $match)"
}
function Wait-Until([scriptblock]$condition,[string]$stage,[int]$seconds=30){
    $until=[DateTime]::UtcNow.AddSeconds($seconds)
    do{$r=&$condition;if($r){return $r};Start-Sleep -Milliseconds 100}while([DateTime]::UtcNow -lt $until)
    throw "Timed out: $stage"
}
function New-Capture([string]$stage){
    $script:capture=[OpenAnimationCapture]::new($out.FullName,$stage,$desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height)
    Start-Sleep -Milliseconds 150
}
function Complete-Capture([double]$nativeMs,[double]$visibleMs=-1,[double]$markerMs=-1,[double]$responseMs=-1,[double]$foregroundMs=-1){
    Start-Sleep -Milliseconds 1000
    $r=$script:capture.Stop($nativeMs);$script:capture=$null
    $r.FirstNativeVisibleMs=$visibleMs;$r.ActualForegroundMs=$foregroundMs;$r.AccessibleMarkerMs=$markerMs;$r.NativeResponseMs=$responseMs
    $results.Cases.Add($r)
    $results|ConvertTo-Json -Depth 9|Set-Content -LiteralPath (Join-Path $out.FullName 'opening-animation.json') -Encoding UTF8
    Write-Host (@{Stage=$r.Stage;MarkEpochMs=$r.MarkEpochMs;FirstChangedMs=$r.MarkToFirstChangedMs;NearFinalMs=$r.MarkToFirstNearFinalMs;TransitionFrames=$r.TransitionalFrames;BlankChangedFrames=$r.BlankChangedFrames;CoherentOpeningFrames=$r.CoherentOpeningFrames;FixedCoordinateCoherentFrames=$r.FixedCoordinateCoherentFrames;CenteredOpeningFrames=$r.CenteredOpeningFrames;FirstNonblankContentMs=$r.FirstNonblankContentMs;MedianSampleMs=$r.MedianIntervalMs;Samples=$r.DiscriminatingPixels;StructureWitnesses=$r.StructureWitnesses;NativeCallMs=$r.NativeCallMs;FirstNativeVisibleMs=$visibleMs;ActualForegroundMs=$foregroundMs;AccessibleMarkerMs=$markerMs;NativeResponseMs=$responseMs;LauncherPid=$r.LauncherPid;LauncherObservedMs=$r.LauncherObservedMs;LauncherCreatedMs=$r.LauncherCreatedMs}|ConvertTo-Json -Compress)
}
function Window-Evidence([string]$stage,[IntPtr]$hwnd){
    $p=[OpenAnimationCapture]::Pid($hwnd);$b=[OpenAnimationCapture]::Bounds($hwnd)
    $entry=[ordered]@{Stage=$stage;Pid=$p;Hwnd=$hwnd.ToInt64();Dpi=[OpenAnimationCapture]::GetDpiForWindow($hwnd);NoRedirection=[OpenAnimationCapture]::NoRedirection($hwnd);Cloak=[OpenAnimationCapture]::Cloak($hwnd);Maximized=[OpenAnimationCapture]::IsZoomed($hwnd);Size=@(($b.Right-$b.Left),($b.Bottom-$b.Top))}
    $results.Windows.Add($entry);Write-Host ($entry|ConvertTo-Json -Compress)
}
function Wait-VisibleApp {
    Wait-Until {if($app.HasExited){throw 'Main process exited unexpectedly'};$h=[OpenAnimationCapture]::Find([uint32]$app.Id,'BD Explorer',$null,$false);if($h -ne [IntPtr]::Zero){$h}} 'actual app visible and uncloaked' 45
}
function Wait-FileMarker([IntPtr]$h,[string]$name='OpenProof-00.txt'){
    Wait-Until {
        try{
            $root=[Windows.Automation.AutomationElement]::FromHandle($h)
            $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$name)
            $row=$root.FindFirst([Windows.Automation.TreeScope]::Descendants,$condition)
            if($row -and -not $row.Current.IsOffscreen -and -not $row.Current.BoundingRectangle.IsEmpty){$row}
        }catch{}
    } 'actual fixture in BD Explorer' 20
}
function Verify-StableInput([string]$stage,[IntPtr]$h,[Diagnostics.Stopwatch]$fromLaunch){
    # One physical click, then wait for the actual selected row (not an
    # arbitrary delay). The slow runner can process input before the next
    # list-layout pass commits selection, so do not send Ctrl+C before it
    # has actually been visibly selected. No forced focus or retry clicks.
    $entry=[ordered]@{Stage=$stage;MsSinceLaunch=-1;ActualFileCopy=$false;Error=$null;CopySentCount=0}
    try{
        $name='OpenProof-00.txt'
        $row=Wait-FileMarker $h $name;$rect=$row.Current.BoundingRectangle
        if([OpenAnimationCapture]::GetForegroundWindow() -ne $h){throw 'Actual root lost foreground before row click.'}
        $before=[OpenAnimationCapture]::SelectedRowPixels($h,[int]$rect.Left,[int]$rect.Top,[int]$rect.Width,[int]$rect.Height)
        if($before -ge 0.80){
            # A retained selection may interpret a slow second click as
            # rename. Choose the other real fixture row before clicking;
            # never accept an already-selected row as click evidence.
            $name='OpenProof-01.txt'
            $row=Wait-FileMarker $h $name;$rect=$row.Current.BoundingRectangle
            $before=[OpenAnimationCapture]::SelectedRowPixels($h,[int]$rect.Left,[int]$rect.Top,[int]$rect.Width,[int]$rect.Height)
        }
        $entry['TargetName']=$name
        $entry['RowBounds']=@($rect.Left,$rect.Top,$rect.Width,$rect.Height)
        $entry['BeforeSelectedPixels']=$before
        if($before -ge 0.80){throw 'No verified unselected fixture row before one physical click.'}
        [OpenAnimationCapture]::ClickAt($h,[int]($rect.Left+[math]::Min(50,$rect.Width/2)),[int]($rect.Top+$rect.Height/2))
        $entry['ClickSentMs']=$fromLaunch.Elapsed.TotalMilliseconds
        $selected=Wait-Until {
            if([OpenAnimationCapture]::GetForegroundWindow() -ne $h -or -not [OpenAnimationCapture]::CopyKeysReleased()){return}
            try{
                $root=[Windows.Automation.AutomationElement]::FromHandle($h)
                $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$name)
                $fresh=$root.FindFirst([Windows.Automation.TreeScope]::Descendants,$condition)
                if(-not $fresh -or $fresh.Current.IsOffscreen){return}
                $b=$fresh.Current.BoundingRectangle
                if($b -ne $rect){return}
                $pattern=$null
                $exposed=$fresh.TryGetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern,[ref]$pattern)
                $uia=$null
                if($exposed){$uia=$pattern.Current.IsSelected;if(-not $uia){return}}
                $pixels=[OpenAnimationCapture]::SelectedRowPixels($h,[int]$b.Left,[int]$b.Top,[int]$b.Width,[int]$b.Height)
                if($pixels -ge 0.80){[pscustomobject]@{SelectedPixels=$pixels;UiASelectionExposed=$exposed;UiASelected=$uia}}
            }catch{}
        } 'actual visible blue selected file row and released keys' 8
        $entry['SelectionObservedMs']=$fromLaunch.Elapsed.TotalMilliseconds
        $entry['SelectionEvidence']=$selected
        [OpenAnimationCapture]::SaveBackground((Join-Path $out.FullName "$stage-selected-before-copy.png"),$desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height)
        [Windows.Forms.Clipboard]::SetText('opening-input-sentinel')
        if([OpenAnimationCapture]::GetForegroundWindow() -ne $h -or -not [OpenAnimationCapture]::CopyKeysReleased()){throw 'Actual root focus or keys changed before Ctrl+C.'}
        $entry['CopySentMs']=$fromLaunch.Elapsed.TotalMilliseconds
        $entry.CopySentCount=1
        [Windows.Forms.SendKeys]::SendWait('^c')
        $expected=Join-Path $fixture.FullName $name
        $actual=Wait-Until {
            try{
                $list=@([Windows.Forms.Clipboard]::GetFileDropList()|ForEach-Object {[string]$_})
                if($list.Count -eq 1 -and $list[0] -ieq $expected){[pscustomobject]@{Paths=@($list[0])}}
            }catch{}
        } 'actual singleton copied fixture file' 8
        $entry['ActualPaths']=$actual.Paths
        $entry.ActualFileCopy=$true;$entry.MsSinceLaunch=$fromLaunch.Elapsed.TotalMilliseconds
    }catch{$entry.Error=$_.Exception.Message;[OpenAnimationCapture]::SaveBackground((Join-Path $out.FullName "$stage-input-failed.png"),$desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height)}
    $results.InputChecks.Add([pscustomobject]$entry);Write-Host ($entry|ConvertTo-Json -Depth 5 -Compress)
}

function Park-Resident([string]$stage) {
    New-Capture $stage
    [OpenAnimationCapture]::ClickCaptionX($appWindow,$capture)
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $null=Wait-Until {if($app.HasExited){throw 'Resident unexpectedly exited'}; -not [OpenAnimationCapture]::IsWindowVisible($appWindow)} 'actual X close-to-resident tray' 12
    $hiddenMs=$clock.Elapsed.TotalMilliseconds
    $desktopStable=Wait-Background $stage
    $results.Hide.Add([pscustomobject]@{Stage=$stage;ApproxRawHiddenMs=$hiddenMs;ThenDesktopStableMs=$desktopStable.Ms;StableBackgroundMatch=$desktopStable.StableMatch})
    Complete-Capture 0 $hiddenMs
}
function Start-ResidentReentry([string]$stage,[switch]$PhysicalShortcut){
    $null=Wait-Background $stage
    New-Capture $stage
    $capture.ObserveRoot($app.Id,$appWindow)
    $launcher=$null
    if($PhysicalShortcut){
        $root=[Windows.Automation.AutomationElement]::FromHandle($explorer)
        $cond=[Windows.Automation.OrCondition]::new([Windows.Automation.Condition[]]@(
            [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,'BD-Open-Shortcut'),
            [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,'BD-Open-Shortcut.lnk')))
        $row=$root.FindFirst([Windows.Automation.TreeScope]::Descendants,$cond)
        if(-not $row -or $row.Current.IsOffscreen -or $row.Current.BoundingRectangle.IsEmpty){throw 'Verified installed shortcut row inaccessible in native Explorer.'}
        $r=$row.Current.BoundingRectangle
        $capture.ObserveLauncher($app.Id)
        $watch=[Diagnostics.Stopwatch]::StartNew()
        [OpenAnimationCapture]::DoubleClickShortcut($explorer,[int]($r.Left+[math]::Min(50,$r.Width/2)),[int]($r.Top+$r.Height/2),$capture)
        $results.Shortcut.PhysicalClick=$true
        $callMs=-1 # Mark time is first physical mouse-down; not PS dispatch time.
    }else{
        $capture.ObserveLauncher($app.Id)
        $capture.Mark();$watch=[Diagnostics.Stopwatch]::StartNew()
        $launcher=Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) -PassThru
        $callMs=$watch.Elapsed.TotalMilliseconds
        $createdMs=-1;try{$createdMs=$capture.CreatedSinceMark($launcher.StartTime)}catch{}
        $results.Invocation.Add([pscustomobject]@{Stage=$stage;LauncherPid=$launcher.Id;StartProcessReturnMs=$callMs;LauncherCreatedMs=$createdMs})
    }
    $same=Wait-VisibleApp;$visibleMs=$capture.ElapsedSinceMark()
    if($same -ne $appWindow){throw 'Resident reopen changed actual HWND'}
    $foregroundMs=-1
    try{
        $null=Wait-Until {[OpenAnimationCapture]::GetForegroundWindow() -eq $same} 'native restored foreground without forced harness focus' 3
        $foregroundMs=$capture.ElapsedSinceMark()
    }catch{Write-Host "Native restored foreground not observed: $stage"}
    # Preserve the actual screenshots even if activation failed. The final
    # assertion still requires foreground without a harness intervention.
    $responseMs=-1
    if([OpenAnimationCapture]::Responds($same)){$responseMs=$capture.ElapsedSinceMark()}
    if($launcher){$null=Wait-Until {$launcher.HasExited} 'secondary launcher exits' 12}
    $null=Wait-FileMarker $same;$markerMs=$capture.ElapsedSinceMark()
    Complete-Capture $callMs $visibleMs $markerMs $responseMs $foregroundMs
    Window-Evidence $stage $same
    Verify-StableInput $stage $same $watch # Upper bound after deliberate visual settling; not first input-ready time.
}
function Rapid-ResidentCycle {
    $stage='bd-rapid-open-close-on'
    $null=Wait-Background $stage
    New-Capture $stage;$capture.ObserveLauncher($app.Id);$capture.ObserveRoot($app.Id,$appWindow)
    $capture.Mark();$watch=[Diagnostics.Stopwatch]::StartNew()
    $launcher=Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) -PassThru
    $callMs=$watch.Elapsed.TotalMilliseconds
    # Poll the already verified resident HWND immediately. A 100ms poll or
    # a UIA walk can outlast the entire decorative 250ms animation.
    $same=$appWindow
    if(-not [OpenAnimationCapture]::WaitRapidForeground($same,[uint32]$app.Id)){throw 'Rapid close exact visible foreground unavailable.'}
    $clickMs=$capture.ElapsedSinceMark()
    $markEpoch=$capture.MarkEpochMs()
    [OpenAnimationCapture]::QuickClickCaptionX($same)
    $null=Wait-Until {if($app.HasExited){throw 'Rapid X unexpectedly exited resident'}; -not [OpenAnimationCapture]::IsWindowVisible($appWindow)} 'actual rapid physical X close' 8
    $hiddenMs=$capture.ElapsedSinceMark()
    $null=Wait-Until {$launcher.HasExited} 'rapid secondary launcher exits' 12
    $desktopStable=Wait-Background $stage
    # Before/after are intentionally the same actual background. Preserve the
    # intermediate real screenshots without inventing a final-screen timing.
    $null=$capture.StopCycle($callMs);$script:capture=$null
    $results['RapidCycle']=[ordered]@{SameRootPid=$app.Id;SameRootHwnd=$same.ToInt64();MarkEpochMs=$markEpoch;ActualPhysicalXMs=$clickMs;ActualRawHiddenMs=$hiddenMs;StableBackgroundMatch=$desktopStable.StableMatch}
    Write-Host ($results.RapidCycle|ConvertTo-Json -Compress)
}
function Complete-CadenceRowEvidence($entry){
        $cases=@($results.Cases|Where-Object {$_.Stage -eq $entry.Stage})
        if($cases.Count -ne 1){throw "Missing or duplicate actual capture for $($entry.Stage)"}
        $case=$cases[0]
        $end=$entry.MarkEpochMs+[math]::Max($entry.ActualMarkerMs,$entry.NativeReadyMs+250)+350
        $runtime=Join-Path $profile 'logs\diagnostic.log'
        $snapshot=$null;$snapshotWait=[Diagnostics.Stopwatch]::StartNew()
        do{
            if(Test-Path -LiteralPath $runtime){
                $snapshot=[OpenAnimationCapture]::ReadOpeningSnapshot($runtime)
                $lines=$snapshot.Lines
                $events=@(foreach($line in $lines){
                    if($line -notmatch '\[OPENING\] (resident|visual motion input cancelled|early launcher handoff)'){continue}
                    $t=[regex]::Match($line,'captured_at_epoch_ms=(\d+)')
                    if(-not $t.Success){continue}
                    $ts=[long]$t.Groups[1].Value
                    if($ts -ge $entry.MarkEpochMs -and $ts -le $end){[pscustomobject]@{RelativeMs=$ts-$entry.MarkEpochMs;Line=$line}}
                })
                $gates=@($events|Where-Object {$_.Line -match 'resident ready gate cloaked'})
                $completions=@($events|Where-Object {$_.Line -match 'resident completion '})
                $releases=@($events|Where-Object {$_.Line -match 'resident compositor_motion='})
                if(($gates.Count -gt 0 -and $releases.Count -gt 0 -and ($completions.Count -gt 0 -or @($releases|Where-Object {$_.Line -match 'retained=true'}).Count -eq 1)) -or @($events|Where-Object {$_.Line -match 'resident (ready gate deadline|prepare skipped)'}).Count -gt 0){break}
            }
            Start-Sleep -Milliseconds 100
        }while($snapshotWait.ElapsedMilliseconds -lt 2000)
        if($null -eq $snapshot){throw "Exact native diagnostic snapshot missing: $($entry.Stage)"}
        # Persist the exact filtered native records before any gate assertion.
        $snapshot.Lines|Set-Content -LiteralPath (Join-Path $out.FullName "$($entry.Stage)-native-opening.log") -Encoding UTF8
        $entry|Add-Member NoteProperty NativeSnapshotBytes $snapshot.Bytes
        $entry|Add-Member NoteProperty NativeSnapshotAtEpochMs $snapshot.AtEpochMs
        $deadline=@($events|Where-Object {$_.Line -match 'resident ready gate deadline; failed open'})
        $cancel=@(foreach($e in $events){
            $m=[regex]::Match($e.Line,'visual motion input cancelled hwnd=(\d+) msg=0x([0-9A-F]+) age_ms=(\d+)')
            if($m.Success -and [long]$m.Groups[1].Value -eq $entry.ExactRootHwnd){
                [pscustomobject]@{RelativeMs=$e.RelativeMs;MessageHex=$m.Groups[2].Value;AgeMs=[int]$m.Groups[3].Value}
            }
        })
        $effect=$null;$releaseMs=-1
        if($releases.Count -eq 1){
            $m=[regex]::Match($releases[0].Line,'compositor_motion=(true|false) completed=(true|false) uncloak=(true|false) ready_ms=(\d+) effect_ms=(\d+)')
            if($m.Success){$releaseMs=$releases[0].RelativeMs;$effect=[pscustomobject]@{Motion=$m.Groups[1].Value -eq 'true';Completed=$m.Groups[2].Value -eq 'true';Uncloaked=$m.Groups[3].Value -eq 'true';ReadyMs=[int]$m.Groups[4].Value;EffectMs=[int]$m.Groups[5].Value;ReleaseMs=$releaseMs;Retained=($releases[0].Line -match 'retained=true')}}
        }
        # Never describe a shrinking old-close snapshot as an opening.
        # Only count an actual centered capture after a confirmed *new*
        # successful animated reveal. Capture timestamps precede the GDI
        # picture, so earlier/ambiguous frames remain in raw CenteredSamples
        # but are not attributed to this reveal.
        $completion=$null
        if($completions.Count -eq 1 -and $gates.Count -eq 1 -and $effect){
            $done=[regex]::Match($completions[0].Line,'gpu_ready=(true|false) dwm_ready=(true|false) gpu_ms=(\d+) dwm_ms=(\d+) elapsed_ms=(\d+)')
            if($done.Success){
                $elapsed=[int]$done.Groups[5].Value
                $completion=[pscustomobject]@{
                    GpuReady=$done.Groups[1].Value -eq 'true';DwmReady=$done.Groups[2].Value -eq 'true';GpuMs=[int]$done.Groups[3].Value;DwmMs=[int]$done.Groups[4].Value;ElapsedMs=$elapsed;
                    Chronological=($gates[0].RelativeMs -le $completions[0].RelativeMs -and $completions[0].RelativeMs -le $releaseMs -and [math]::Abs($completions[0].RelativeMs-$gates[0].RelativeMs-$elapsed) -le 25 -and [math]::Abs($releaseMs-$gates[0].RelativeMs-$effect.ReadyMs) -le 25)
                }
            }
        }
        $newShape=@()
        if($effect -and $effect.Motion -and $effect.Completed -and $effect.Uncloaked -and $effect.EffectMs -eq 250){
            $newShape=@($case.CenteredSamples|Where-Object {
                if(-not $_ -or -not $_.ExactRootGeometry -or $_.Ms -lt $releaseMs -or $_.Ms -gt ($releaseMs+250+2*$case.MedianIntervalMs)){return $false}
                if($_.Centered){return $true}
                if(-not $_.ColorGates){return $false}
                # Three individually sampled edges PLUS real transformed text/file-list
                # structure are evidence of a centered transition, even if the fourth
                # edge has insufficient discriminating pixels. Preserve raw baselines.
                $edges=0
                foreach($side in @('Left','Right','Top','Bottom')){
                    if($_."${side}Baseline" -ge .65 -and $_."${side}Alpha" -lt .18 -and $_.CenterAlpha-$_."${side}Alpha" -gt .12){$edges++}
                }
                $edges -ge 3 -and $_.CenterAlpha -gt .15 -and $_.CenterAlpha -lt .92 -and $_.ScaledActualStructure -ge [math]::Max(10,$_.StructureWitnesses*.2)
            })
        }
        $afterMove=@($newShape|Where-Object {$entry.PassiveMove -and $_.Ms -ge $entry.PassiveMoveMs})
        $ownerMode=$env:MTT_RESIDENT_OWNER_CLOAK_DIAG -eq '1'
        $ownerSamples=@($case.NativeSamples | Where-Object {$_ -and $_.Ms -ge ($entry.RawHiddenRelativeMs-20) -and $_.Ms -lt 0 -and $_.Visible -and $_.OwnerCloak})
        $ownerBad=@($ownerSamples | Where-Object {!$_.Held -or $_.Cloaked -ne 1 -or $_.Foreground -or $_.Iconic -or -not $_.OwnerGeometry -or $_.OwnerRoiBackgroundMatch -lt .98 -or ($_.Ms-$entry.RawHiddenRelativeMs) -lt 520})
        $closeMotion=@($case.NativeSamples | Where-Object {$_ -and $_.Ms -ge ($entry.RawHiddenRelativeMs-30) -and $_.Ms -lt 0 -and -not $_.Visible -and ($_.CloseBackgroundFraction -gt .05 -and $_.CloseBackgroundFraction -lt .95 -or $_.CloseMixedFraction -gt .10)})
        $entry|Add-Member NoteProperty OwnerCloakSamples $ownerSamples.Count
        $entry|Add-Member NoteProperty OwnerCloakBadSamples $ownerBad
        $entry|Add-Member NoteProperty ActualNativeCloseTransitionFrames $closeMotion.Count
        $early=@($case.NativeSamples|Where-Object {
            if(-not $_ -or $_.Ms -lt $entry.RawHiddenRelativeMs -or -not $_.Visible){return $false}
            if($ownerMode -and $_.Cloaked -eq 1 -and $_.OwnerCloak -and -not $_.Foreground -and $_.OwnerGeometry -and $_.OwnerRoiBackgroundMatch -ge .98){return $false}
            if($ownerMode -and $ownerSamples.Count -gt 0 -and $_.Ms -ge 0 -and $_.Cloaked -eq 1){return $false}
            $_.Held -or ($_.Cloaked -eq 0 -and $_.EndMs -lt ($releaseMs-20))
        })
        $firstNewFinal=@($case.Samples|Where-Object {$_.Ms -ge $releaseMs -and $_.Final -ge $_.DiscriminatingPixels*.90}|Select-Object -First 1)
        $entry|Add-Member NoteProperty PrematureNativeVisibleSamples $early
        $authentic=@($case.Samples|Where-Object {$_ -and $_.Ms -ge $releaseMs -and $_.Black -lt $_.DiscriminatingPixels*.90 -and
            ($_.Final -ge $_.DiscriminatingPixels*.9 -or $_.ActualStructure -ge [math]::Max(3,$case.StructureWitnesses*.15))}|Select-Object -First 1)
        # A true centered actual frame is also a valid first-content witness
        # even when the fixed-coordinate structure moves with the scale.
        $firstAuthentic=-1
        if($authentic.Count -eq 1){$firstAuthentic=$authentic[0].Ms}
        foreach($shape in $newShape){if($firstAuthentic -lt 0 -or $shape.Ms -lt $firstAuthentic){$firstAuthentic=$shape.Ms}}
        $entry|Add-Member NoteProperty PostReleaseFirstContentMs $firstAuthentic
        $entry|Add-Member NoteProperty GateEnterMs $(if($gates.Count -eq 1){$gates[0].RelativeMs}else{-1})
        $entry|Add-Member NoteProperty EarlyHandoff @($events|Where-Object {$_.Line -match 'early launcher handoff'})
        $entry|Add-Member NoteProperty RetainedFallback @($events|Where-Object {$_.Line -match 'retained fallback'})
        $entry|Add-Member NoteProperty PostReleaseFinalMs $(if($firstNewFinal.Count -eq 1){$firstNewFinal[0].Ms}else{-1})
        $entry|Add-Member NoteProperty NativeGateCount $gates.Count
        $entry|Add-Member NoteProperty NativeCompletionCount $completions.Count
        $entry|Add-Member NoteProperty NativeCompletionEvidence $completion
        $entry|Add-Member NoteProperty NativeDeadlineCount $deadline.Count
        $entry|Add-Member NoteProperty NativeEffect $effect
        $entry|Add-Member NoteProperty InputCancellations $cancel
        $entry|Add-Member NoteProperty GenuineNewCenteredFrames $newShape
        $entry|Add-Member NoteProperty CenteredFramesAfterActualMove $afterMove.Count
        $entry|Add-Member NoteProperty NativePrepareSkips @($events|Where-Object {$_.Line -match 'resident prepare skipped'})
        $entry|Add-Member NoteProperty ExactNativeEvents $events
        $hiddenPresents=@(foreach($line in $snapshot.Lines){
            if($line -notmatch '\[OWNER-CLOAK\] hidden present'){continue}
            $t=[regex]::Match($line,'captured_at_epoch_ms=(\d+)')
            if($t.Success){
                $relative=[long]$t.Groups[1].Value-$entry.MarkEpochMs
                if($relative -ge ($entry.RawHiddenRelativeMs-20) -and $relative -lt 0){
                    [pscustomobject]@{RelativeMs=$relative;Line=$line}
                }
            }
        })
        $entry|Add-Member NoteProperty HiddenProbePresents $hiddenPresents
        $receipt=@(foreach($line in $snapshot.Lines){if($line -match '\[OWNER-CLOAK\] exact_composed_receipt .*released=true' -and $line -match 'captured_at_epoch_ms=(\d+)'){$at=[long]$Matches[1]-$entry.MarkEpochMs;if($at -ge 0 -and $at -le ($releaseMs+30)){$line}}})
        $entry|Add-Member NoteProperty ExactComposedReceiptCount $receipt.Count
        $copy=@($results.InputChecks|Where-Object {$_.Stage -eq $entry.Stage -and $_.ActualFileCopy})
        $entry|Add-Member NoteProperty CopyVerified ($copy.Count -eq 1 -and $copy[0].CopySentCount -eq 1 -and $copy[0].SelectionEvidence.SelectedPixels -ge 0.80)
        Write-Host ($entry|ConvertTo-Json -Depth 8 -Compress)
}
function Test-CadenceRowFailed($entry){
        $row=$entry;$effect=$row.NativeEffect;$done=$row.NativeCompletionEvidence
        $cases=@($results.Cases|Where-Object {$_.Stage -eq $row.Stage})
        # Missing native motion is an actual failed case, not a StrictMode
        # null-property exception. All gate requirements remain unchanged.
        if(-not $effect -or $cases.Count -ne 1){return $true}
        $ready=if($effect.Retained){
            if($row.DirtyWhileHidden){return $true}
            $freshWarm=@($row.HiddenProbePresents|Where-Object {$_.RelativeMs -gt -2000})
            $ageProven=$env:MTT_RESIDENT_OWNER_CLOAK_DIAG -eq '1' -and $freshWarm.Count -gt 0 -and $row.OwnerCloakSamples -gt 0 -and $row.ExactComposedReceiptCount -eq 1 -and $row.RequestedDwellMs -ge 550
            $row.NativeCompletionCount -eq 0 -and $ageProven -and $row.NativeGateCount -eq 1 -and [math]::Abs($effect.ReleaseMs-$row.GateEnterMs-$effect.ReadyMs) -le 25
        }else{$row.NativeCompletionCount -eq 1 -and $done -and $done.GpuReady -and $done.DwmReady -and $done.Chronological -and $done.ElapsedMs -lt 550}
        $case=$cases[0]
        $moveBad=$row.PassiveMove -and ($row.PassiveMoveMs -lt ($effect.ReleaseMs-20) -or $row.PassiveMoveMs -gt ($effect.ReleaseMs+250) -or $row.CenteredFramesAfterActualMove -lt 1)
        $premature=$row.NativeFirstUncloakedVisibleMs -lt ($effect.ReleaseMs-20) -or @($row.PrematureNativeVisibleSamples|Where-Object {$null -ne $_}).Count -ne 0
        $dwellOk=$row.ActualRawHiddenToLaunchMs -ge $row.RequestedDwellMs -and $row.ActualRawHiddenToLaunchMs -le ($row.RequestedDwellMs+100)
        $cancelled=@($row.InputCancellations|Where-Object {$_ -and $_.RelativeMs -ge ($effect.ReleaseMs-20) -and $_.RelativeMs -le ($effect.ReleaseMs+250)}).Count -ne 0
        -not $row.ExactGeometry -or -not $row.CopyVerified -or $row.BlackFrames -ne 0 -or $row.ResponseMs -lt 0 -or $row.HiddenHeldSamples -lt 1 -or -not $dwellOk -or @($case.NativeSamples).Count -lt 2 -or $row.NativePollSamples -lt 1 -or
        $row.NativeGateCount -ne 1 -or $row.NativeDeadlineCount -ne 0 -or @($row.NativePrepareSkips|Where-Object {$null -ne $_}).Count -ne 0 -or
        -not $ready -or $row.PostReleaseFirstContentMs -lt $effect.ReleaseMs -or
        -not $effect -or -not $effect.Motion -or -not $effect.Completed -or -not $effect.Uncloaked -or $effect.EffectMs -ne 250 -or $effect.ReadyMs -ge 550 -or
        @($row.GenuineNewCenteredFrames|Where-Object {$null -ne $_}).Count -lt 1 -or $row.PostReleaseFinalMs -lt $effect.ReleaseMs -or $row.PostReleaseFinalMs -gt ($effect.ReleaseMs+250+[math]::Max(80,3*$case.MedianIntervalMs)) -or
        $premature -or $moveBad -or $cancelled -or @($row.OwnerCloakBadSamples|Where-Object {$_}).Count -ne 0 -or
        (($row.RequestedDwellMs -lt 550 -or $row.DirtyWhileHidden) -and $row.OwnerCloakSamples -ne 0)
}

# Independent actual shell/hit-test witness. A separate disposable WinForms
# process behind the real product is never a replacement for root pixel proof.
function Read-AccessibleShellNames([IntPtr]$handle) {
    if($handle -eq [IntPtr]::Zero){return @()}
    try{
        $element=[Windows.Automation.AutomationElement]::FromHandle($handle)
        @($element.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition)|ForEach-Object {
            try{if(-not $_.Current.IsOffscreen -and $_.Current.Name){$_.Current.Name}}catch{}
        })
    }catch{ @() }
}
function Test-OwnerCloakBehind {
    $proof=[ordered]@{Error=$null;RootPid=$app.Id;RootHwnd=$appWindow.ToInt64();OwnerCloakActive=$false;FocusLeak=$false;ClickReceived=$false;TypedText=$false;VisibleTaskbar=@();HiddenTaskbar=@();VisibleSwitcher=@();HiddenSwitcher=@();Metrics=@();GPUCounterAvailable=$false}
    $results['OwnerCloakBehind']=$proof
    $testDir=New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ('BDBeneath-'+[Guid]::NewGuid().ToString('N')))
    $title='BD Underlying Proof '+$testDir.Name
    $testState=Join-Path $testDir.FullName 'witness.json'
    $testScript=Join-Path $testDir.FullName 'witness.ps1'
    @'
param([string]$Title,[string]$State,[int]$X,[int]$Y)
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
$f=New-Object Windows.Forms.Form
$f.Text=$Title;$f.StartPosition='Manual';$f.Location=[Drawing.Point]::new($X,$Y);$f.Size=[Drawing.Size]::new(310,170)
$b=New-Object Windows.Forms.Button;$b.Text='Underlying button';$b.Location=[Drawing.Point]::new(20,20);$b.Size=[Drawing.Size]::new(210,36)
$t=New-Object Windows.Forms.TextBox;$t.Location=[Drawing.Point]::new(20,75);$t.Size=[Drawing.Size]::new(220,25)
$script:clicks=0
function Store-Witness{ @{Clicks=$script:clicks;Text=$t.Text}|ConvertTo-Json -Compress|Set-Content -LiteralPath $State -Encoding ASCII }
$b.Add_Click({$script:clicks++;Store-Witness});$t.Add_TextChanged({Store-Witness})
$f.Controls.Add($b);$f.Controls.Add($t);Store-Witness
[void]$f.ShowDialog()
'@ | Set-Content -LiteralPath $testScript -Encoding UTF8
    $rect=[OpenAnimationCapture]::ClientScreenBounds($appWindow)
    $process=$null
    try{
        $arguments=@('-NoProfile','-Sta','-File',('"{0}"' -f $testScript),'-Title',('"{0}"' -f $title),'-State',('"{0}"' -f $testState),'-X',($rect.Left+80),'-Y',($rect.Top+85))
        $process=Start-Process powershell.exe -ArgumentList $arguments -PassThru
        $under=Wait-Until {$h=[OpenAnimationCapture]::Find([uint32]$process.Id,$title,$null,$false);if($h -ne [IntPtr]::Zero){$h}} 'separate real underlying window' 20
        $element=[Windows.Automation.AutomationElement]::FromHandle($under)
        $button=$element.FindFirst([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,'Underlying button'))
        $editor=$element.FindFirst([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::Edit))
        if(!$button -or !$editor){throw 'Underlying real controls unavailable.'}
        $b=$button.Current.BoundingRectangle;$e=$editor.Current.BoundingRectangle
        $bx=[int]($b.Left+$b.Width/2);$by=[int]($b.Top+$b.Height/2);$tx=[int]($e.Left+$e.Width/2);$ty=[int]($e.Top+$e.Height/2)
        [OpenAnimationCapture]::Focus($appWindow)
        $null=Wait-Until {[OpenAnimationCapture]::GetForegroundWindow() -eq $appWindow} 'exact root visible positive shell control' 8
        if([OpenAnimationCapture]::HitPid($bx,$by) -ne $app.Id){throw 'Underlying control not covered by the prior visible root.'}
        $bar=[OpenAnimationCapture]::FindWindowW('Shell_TrayWnd',$null)
        $proof.VisibleTaskbar=@(Read-AccessibleShellNames $bar)
        [OpenAnimationCapture]::OpenTaskSwitcher()
        try{
            Start-Sleep -Milliseconds 700
            $proof.VisibleSwitcher=@(Read-AccessibleShellNames ([OpenAnimationCapture]::GetForegroundWindow()))
            [OpenAnimationCapture]::SaveBackground((Join-Path $out.FullName 'owner-visible-switcher.png'),$desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height)
        }finally{[OpenAnimationCapture]::EscapeTaskSwitcher()}
        [OpenAnimationCapture]::Focus($appWindow)
        $null=Wait-Until {[OpenAnimationCapture]::GetForegroundWindow() -eq $appWindow} 'root restored before physical X' 8
        [OpenAnimationCapture]::QuickClickCaptionX($appWindow)
        if(-not [OpenAnimationCapture]::WaitRawHiddenHeld($appWindow,[uint32]$app.Id)){throw 'Exact physical X hid no root.'}
        Start-Sleep -Milliseconds 1800
        $proof.OwnerCloakActive=[OpenAnimationCapture]::IsWindowVisible($appWindow) -and [OpenAnimationCapture]::OwnerCloak($appWindow) -and [OpenAnimationCapture]::Cloak($appWindow) -eq 1
        $proof.FocusLeak=[OpenAnimationCapture]::GetForegroundWindow() -eq $appWindow
        $proof.HiddenTaskbar=@(Read-AccessibleShellNames $bar)
        [OpenAnimationCapture]::SaveBackground((Join-Path $out.FullName 'owner-beneath-hidden.png'),$desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height)
        [OpenAnimationCapture]::OpenTaskSwitcher()
        try{
            Start-Sleep -Milliseconds 700
            $proof.HiddenSwitcher=@(Read-AccessibleShellNames ([OpenAnimationCapture]::GetForegroundWindow()))
            [OpenAnimationCapture]::SaveBackground((Join-Path $out.FullName 'owner-hidden-switcher.png'),$desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height)
        }finally{[OpenAnimationCapture]::EscapeTaskSwitcher()}
        Start-Sleep -Milliseconds 200
        [OpenAnimationCapture]::ClickFixture($bx,$by,[uint32]$process.Id)
        [OpenAnimationCapture]::ClickFixture($tx,$ty,[uint32]$process.Id)
        if([OpenAnimationCapture]::Pid([OpenAnimationCapture]::GetForegroundWindow()) -ne $process.Id){throw 'Actual keyboard focus is not the underlying process.'}
        [Windows.Forms.SendKeys]::SendWait('ownercloakwitness')
        $clicked=Wait-Until {
            try{$w=Get-Content -LiteralPath $testState -Raw|ConvertFrom-Json;if($w.Clicks -eq 1 -and $w.Text -ceq 'ownercloakwitness'){$w}}catch{}
        } 'real click and keyboard delivered behind the product' 8
        $proof.ClickReceived=$clicked.Clicks -eq 1;$proof.TypedText=$clicked.Text -ceq 'ownercloakwitness'
        [OpenAnimationCapture]::SaveBackground((Join-Path $out.FullName 'owner-beneath-input.png'),$desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height)
        $watch=[Diagnostics.Stopwatch]::StartNew()
        $first=(Get-Process -Id $app.Id)
        $before=$first.TotalProcessorTime.TotalMilliseconds
        $initialBytes=$first.PrivateMemorySize64
        $first.Dispose()
        # Measure actual static interval, not the busy physical open/close fixture.
        for($i=0;$i -lt 20;$i++){
            $proc=Get-Process -Id $app.Id
            try{
                $gpu=$null
                try{
                    $engines=@((Get-Counter '\GPU Engine(*)\Utilization Percentage' -ErrorAction Stop).CounterSamples|Where-Object {$_.InstanceName -like "pid_$($app.Id)_*"})
                    if($engines.Count){$gpu=($engines|Measure-Object CookedValue -Sum).Sum;$proof.GPUCounterAvailable=$true}
                }catch{}
                $proof.Metrics+=@{Ms=$watch.Elapsed.TotalMilliseconds;CpuMs=$proc.TotalProcessorTime.TotalMilliseconds;PrivateBytes=$proc.PrivateMemorySize64;WorkingSet=$proc.WorkingSet64;GPU=$gpu;OwnerCloak=[OpenAnimationCapture]::OwnerCloak($appWindow);NativeVisible=[OpenAnimationCapture]::IsWindowVisible($appWindow);NativeCloak=[OpenAnimationCapture]::Cloak($appWindow);Foreground=[OpenAnimationCapture]::GetForegroundWindow() -eq $appWindow}
            }finally{$proc.Dispose()}
            Start-Sleep -Milliseconds 1000
        }
        $last=Get-Process -Id $app.Id
        try{$proof['CpuOneCorePercent']=100*($last.TotalProcessorTime.TotalMilliseconds-$before)/$watch.Elapsed.TotalMilliseconds;$proof['PrivateDeltaBytes']=$last.PrivateMemorySize64-$initialBytes}finally{$last.Dispose()}
        $proof['UnderResourceMs']=$watch.Elapsed.TotalMilliseconds
        $proof.FocusLeak=$proof.FocusLeak -or @($proof.Metrics|Where-Object {$_.Foreground}).Count -gt 0
        $proof['OwnerCloakAfterInput']=[OpenAnimationCapture]::IsWindowVisible($appWindow) -and [OpenAnimationCapture]::OwnerCloak($appWindow) -and [OpenAnimationCapture]::Cloak($appWindow) -eq 1
        $proof['VisibleTaskbarPositive']=@($proof.VisibleTaskbar|Where-Object {$_ -match 'BD Explorer'}).Count -gt 0
        $proof['TaskbarHiddenEntry']=@($proof.HiddenTaskbar|Where-Object {$_ -match 'BD Explorer'}).Count -gt 0
        $proof['VisibleSwitcherPositive']=@($proof.VisibleSwitcher|Where-Object {$_ -match 'BD Explorer'}).Count -gt 0 -and @($proof.VisibleSwitcher|Where-Object {$_ -like "*$($testDir.Name)*"}).Count -gt 0
        $proof['HiddenSwitcherUnderlying']=@($proof.HiddenSwitcher|Where-Object {$_ -like "*$($testDir.Name)*"}).Count -gt 0
        $proof['HiddenSwitcherEntry']=@($proof.HiddenSwitcher|Where-Object {$_ -match 'BD Explorer'}).Count -gt 0
        $proof['UnexpectedActivationLog']=@([OpenAnimationCapture]::ReadOpeningSnapshot((Join-Path $profile 'logs\diagnostic.log')).Lines|Where-Object {$_ -match '\[OWNER-CLOAK\] unexpected root activation_or_input'}).Count
    }catch{$proof.Error=$_.Exception.Message}
    finally{
        if($process -and -not $process.HasExited){Stop-Process -Id $process.Id -Force}
        if(Test-Path -LiteralPath $testDir.FullName){Remove-Item -LiteralPath $testDir.FullName -Recurse -Force}
    }
    $results|ConvertTo-Json -Depth 12|Set-Content -LiteralPath (Join-Path $out.FullName 'rapid-cadence.json') -Encoding UTF8
}

function Rapid-CadenceAcceptance {
    $matrix=[Collections.Generic.List[object]]::new()
    $results['RapidCadenceMatrix']=$matrix
    $results['DiagnosticOnly']=$false
    $results['LaunchRoute']='Actual native X; exact installed executable, no arguments; same RESTORE_MESSAGE path as plain shortcut. Ordinary proof separately verifies the physical installed shortcut.'
    $results['MatrixRequestedDwellMs']=@(0,250,750,1500,3000,7000)
    $modes=@(@('max','normal')|Where-Object {$RapidCadenceMode -eq 'both' -or $_ -eq $RapidCadenceMode})
    $pointers=@(@($false,$true)|Where-Object {$RapidCadencePointer -eq 'both' -or $_ -eq ($RapidCadencePointer -eq 'hover')})
    $expectedStages=@(foreach($mode in $modes){foreach($dwell in $results.MatrixRequestedDwellMs){foreach($move in $pointers){'bd-cadence-{0}-{1:D4}-{2}' -f $mode,$dwell,$(if($move){'hover'}else{'still'})}}})
    $expectedCount=$expectedStages.Count
    $results['CadenceShard']=[ordered]@{Mode=$RapidCadenceMode;Pointer=$RapidCadencePointer;ExpectedRows=$expectedCount;ExpectedStages=$expectedStages}
    $results['CadenceFixtures']=[Collections.Generic.List[object]]::new()
    foreach($mode in $modes){
        if($mode -eq 'normal'){
            [OpenAnimationCapture]::RestoreCaption($appWindow)
            $null=Wait-Until {-not [OpenAnimationCapture]::IsZoomed($appWindow) -and [OpenAnimationCapture]::GetForegroundWindow() -eq $appWindow} 'actual caption restore to normal window' 8
            $null=Wait-FileMarker $appWindow
            Start-Sleep -Milliseconds 400 # fixture geometry settling; never inside the requested reopen dwell
            $work=[Windows.Forms.Screen]::FromHandle($appWindow).WorkingArea
            $beforeDrag=[OpenAnimationCapture]::Bounds($appWindow)
            [OpenAnimationCapture]::PlaceNormalByCaptionDrag($appWindow,$work.Left,$work.Top,$work.Right,$work.Bottom)
            $afterDrag=[OpenAnimationCapture]::Bounds($appWindow)
            $results['NormalCaptionDrag']=[ordered]@{Before=@($beforeDrag.Left,$beforeDrag.Top,$beforeDrag.Right,$beforeDrag.Bottom);After=@($afterDrag.Left,$afterDrag.Top,$afterDrag.Right,$afterDrag.Bottom);ActualMoved=$true}
            Start-Sleep -Milliseconds 300 # only fixture placement, not reopening latency
        }
        $work=[Windows.Forms.Screen]::FromHandle($appWindow).WorkingArea
        $zoom=[OpenAnimationCapture]::IsZoomed($appWindow)
        if($zoom -ne ($mode -eq 'max')){throw "Actual root not in expected $mode geometry"}
        $bounds=[OpenAnimationCapture]::Bounds($appWindow);$client=[OpenAnimationCapture]::ClientScreenBounds($appWindow)
        $initialBounds=@($bounds.Left,$bounds.Top,$bounds.Right,$bounds.Bottom,$client.Left,$client.Top,$client.Right,$client.Bottom)
        if(-not [OpenAnimationCapture]::ClientStripsUncovered($appWindow,$work.Left,$work.Top,$work.Right,$work.Bottom)){throw "Actual $mode client edge strip outside work area or occluded; do not infer visual geometry."}
        if($mode -eq 'normal' -and ($bounds.Left -lt $work.Left -or $bounds.Top -lt $work.Top -or $bounds.Right -gt $work.Right -or $bounds.Bottom -gt $work.Bottom)){throw 'Actual normal outer rectangle outside work area.'}
        $results.CadenceFixtures.Add([pscustomobject]@{Mode=$mode;Work=@($work.Left,$work.Top,$work.Right,$work.Bottom);Bounds=$initialBounds;AllClientStripsUncovered=$true})
        Window-Evidence "cadence-$mode-start" $appWindow
        foreach($dwell in $results.MatrixRequestedDwellMs){
            foreach($move in $pointers){
                $label=if($move){'hover'}else{'still'}
                $stage='bd-cadence-{0}-{1:D4}-{2}' -f $mode,$dwell,$label
                Write-Host "Cadence begin $stage"
                if(-not [OpenAnimationCapture]::ClientStripsUncovered($appWindow,$work.Left,$work.Top,$work.Right,$work.Bottom)){throw "Actual client edge strip covered before $stage"}
                $script:capture=[OpenAnimationCapture]::new($out.FullName,$stage,$desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height,$background)
                $capture.ObserveRoot($app.Id,$appWindow);$capture.ObserveLauncher($app.Id)
                Start-Sleep -Milliseconds 70 # warm capture before physical X
                [OpenAnimationCapture]::QuickClickCaptionX($appWindow)
                if(-not [OpenAnimationCapture]::WaitRawHiddenHeld($appWindow,[uint32]$app.Id)){throw "Physical X did not hide/hold exact resident root: $stage"}
                $hidden=[Diagnostics.Stopwatch]::StartNew()
                $dirty=$mode -eq 'normal' -and -not $move -and $dwell -eq 1500
                $dirtyName='A-Warm-Changed-While-Hidden.txt'
                if($dirty){[IO.File]::WriteAllText((Join-Path $fixture.FullName $dirtyName),'Actual synthetic hidden directory mutation.')}
                $hiddenSamples=[OpenAnimationCapture]::WaitHeldDwell($appWindow,[uint32]$app.Id,$dwell,$hidden,($env:MTT_RESIDENT_OWNER_CLOAK_DIAG -eq '1'))
                $actualDwell=$hidden.Elapsed.TotalMilliseconds
                $capture.Mark();$launchWatch=[Diagnostics.Stopwatch]::StartNew()
                $launcher=Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) -PassThru
                $callMs=$launchWatch.Elapsed.TotalMilliseconds
                $new=$capture.WaitCadenceForeground($appWindow,[uint32]$app.Id,$move)
                Write-Host "Cadence $stage raw hidden dwell=$actualDwell native ready=$($new.NativeReadyMs) passive move=$($new.PassiveMoveMs)"
                $responseMs=-1;if([OpenAnimationCapture]::Responds($appWindow)){$responseMs=$capture.ElapsedSinceMark()}
                $null=Wait-Until {$launcher.HasExited} 'secondary launcher exits' 12
                $null=Wait-FileMarker $appWindow;$markerMs=$capture.ElapsedSinceMark()
                if($dirty){$null=Wait-FileMarker $appWindow $dirtyName}
                Complete-Capture $callMs $new.NativeReadyMs $markerMs $responseMs $new.NativeReadyMs
                Window-Evidence $stage $appWindow
                Verify-StableInput $stage $appWindow $launchWatch
                $case=$results.Cases[$results.Cases.Count-1]
                $final=[OpenAnimationCapture]::Bounds($appWindow);$finalClient=[OpenAnimationCapture]::ClientScreenBounds($appWindow)
                $endBounds=@($final.Left,$final.Top,$final.Right,$final.Bottom,$finalClient.Left,$finalClient.Top,$finalClient.Right,$finalClient.Bottom)
                $matrix.Add([pscustomobject][ordered]@{
                    Stage=$stage;Mode=$mode;RequestedDwellMs=$dwell;ActualRawHiddenToLaunchMs=$actualDwell;RawHiddenRelativeMs=-$actualDwell;HiddenHeldSamples=$hiddenSamples;
                    DirtyWhileHidden=$dirty;PassiveMove=$move;PassiveMoveMs=$new.PassiveMoveMs;ExactRootPid=$app.Id;ExactRootHwnd=$appWindow.ToInt64();MarkEpochMs=$case.MarkEpochMs;
                    NativeReadyMs=$new.NativeReadyMs;NativeFirstUncloakedVisibleMs=$new.FirstUncloakedVisibleMs;NativePollSamples=$new.PollSamples;NativeCloakedSamples=$new.VisibleCloakedSamples;
                    ResponseMs=$responseMs;ActualMarkerMs=$markerMs;CoherentFrames=$case.CoherentOpeningFrames;CenteredFrames=$case.CenteredOpeningFrames;BlackFrames=$case.BlankChangedFrames;
                    ExactGeometry=($case.VisibleRootSamples -gt 0 -and $case.VisibleRootGeometryChanges -eq 0 -and $case.ObservedRootHwnd -eq $appWindow.ToInt64() -and [OpenAnimationCapture]::Pid($appWindow) -eq $app.Id -and [OpenAnimationCapture]::IsZoomed($appWindow) -eq $zoom -and ($initialBounds -join ',') -eq ($endBounds -join ',') -and -not [OpenAnimationCapture]::Hold($appWindow) -and [OpenAnimationCapture]::ClientStripsUncovered($appWindow,$work.Left,$work.Top,$work.Right,$work.Bottom))
                })
                # Raw checkpoint first; even a failing native snapshot retains real captures and input.
                $results|ConvertTo-Json -Depth 12|Set-Content -LiteralPath (Join-Path $out.FullName 'rapid-cadence.json') -Encoding UTF8
                $entry=$matrix[$matrix.Count-1]
                Complete-CadenceRowEvidence $entry
                $rowFailed=Test-CadenceRowFailed $entry
                $entry|Add-Member NoteProperty StrictPassed (-not $rowFailed)
                $results|ConvertTo-Json -Depth 12|Set-Content -LiteralPath (Join-Path $out.FullName 'rapid-cadence.json') -Encoding UTF8
                Write-Host "Cadence actual row $stage passed=$(-not $rowFailed)"
                if($dirty){
                    Remove-Item -LiteralPath (Join-Path $fixture.FullName $dirtyName)
                    $null=Wait-Until {
                        try {
                            $root=[Windows.Automation.AutomationElement]::FromHandle($appWindow)
                            $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$dirtyName)
                            -not $root.FindFirst([Windows.Automation.TreeScope]::Descendants,$condition)
                        }catch{ $false }
                    } 'deleted synthetic dirty fixture no longer visible' 20
                }
            }
        }
    }
    if($env:MTT_RESIDENT_OWNER_CLOAK_FIXTURE -eq '1'){Test-OwnerCloakBehind}
    $actualStages=@($matrix|ForEach-Object {$_.Stage})
    $roots=@($matrix|ForEach-Object {"$($_.ExactRootPid):$($_.ExactRootHwnd)"}|Select-Object -Unique)
    if($matrix.Count -ne $expectedCount -or $roots.Count -ne 1 -or @($actualStages|Select-Object -Unique).Count -ne $expectedCount -or
       @(Compare-Object -ReferenceObject $expectedStages -DifferenceObject $actualStages).Count -ne 0 -or @($matrix|Where-Object {-not $_.StrictPassed}).Count -ne 0){throw "Complete strict actual cadence shard missing ($($matrix.Count)/$expectedCount)."}
    $results['CadenceShard']['StrictPassed']=$true
    $results|ConvertTo-Json -Depth 12|Set-Content -LiteralPath (Join-Path $out.FullName 'rapid-cadence.json') -Encoding UTF8
    Write-Host "All $expectedCount actual 250ms cadence shard cycles passed: mode=$RapidCadenceMode pointer=$RapidCadencePointer; new centered frames, passive hover survives, no premature raw visibility or black, same root and actual copy."
}
function Native-Show([string]$stage,[IntPtr]$hwnd,[int]$show){
    New-Capture $stage;$capture.Mark();$watch=[Diagnostics.Stopwatch]::StartNew()
    $null=[OpenAnimationCapture]::ShowWindow($hwnd,$show)
    $null=[OpenAnimationCapture]::SetForegroundWindow($hwnd);$callMs=$watch.Elapsed.TotalMilliseconds
    $null=Wait-Until {[OpenAnimationCapture]::IsWindowVisible($hwnd) -and -not [OpenAnimationCapture]::IsIconic($hwnd) -and [OpenAnimationCapture]::GetForegroundWindow() -eq $hwnd} 'native visible and foreground' 10
    Complete-Capture $callMs $watch.Elapsed.TotalMilliseconds;Window-Evidence $stage $hwnd
}
function Get-ResidentGateEvidence($case,$runtimeLines){
    if($case.MarkEpochMs -le 0){throw "Missing exact UTC capture start for $($case.Stage)"}
    $last=$case.MarkEpochMs+[math]::Max($case.FirstNativeVisibleMs,[math]::Max($case.ActualForegroundMs,$case.MarkToFirstNearFinalMs))+100
    $events=@(foreach($line in $runtimeLines){
        if($line -notmatch '\[OPENING\] resident'){continue}
        $match=[regex]::Match($line,'captured_at_epoch_ms=(\d+)')
        if(-not $match.Success){continue}
        $ts=[long]$match.Groups[1].Value
        if($ts -ge $case.MarkEpochMs -and $ts -le $last){[pscustomobject]@{At=$ts;Text=$line}}
    })
    $gates=@($events|Where-Object {$_.Text -match '\[OPENING\] resident ready gate cloaked'})
    $completions=@($events|Where-Object {$_.Text -match '\[OPENING\] resident completion '})
    $releases=@($events|Where-Object {$_.Text -match '\[OPENING\] resident compositor_motion='})
    $deadlines=@($events|Where-Object {$_.Text -match '\[OPENING\] resident ready gate deadline; failed open'})
    if($gates.Count -eq 1 -and $releases.Count -eq 1 -and $completions.Count -eq 0 -and $deadlines.Count -eq 0 -and $releases[0].Text -match 'retained=true'){
        $reveal=[regex]::Match($releases[0].Text,'compositor_motion=(true|false) completed=(true|false) uncloak=(true|false) ready_ms=(\d+) effect_ms=(\d+)')
        if(-not $reveal.Success -or [math]::Abs(($releases[0].At-$gates[0].At)-[int]$reveal.Groups[4].Value) -gt 25){throw 'Retained-frame exact timestamp evidence mismatch.'}
        if($case.Stage -eq 'bd-prewarm-first-reopen-on'){throw 'First hidden login cannot take a retained-frame path.'}
        return [pscustomobject]@{Stage=$case.Stage;CaptureStartEpochMs=$case.MarkEpochMs;GateEpochMs=$gates[0].At;CompletionEpochMs=$null;ReleaseEpochMs=$releases[0].At;DeadlineEpochMs=$null;ReleaseKind='retained-composed';GpuReady=$null;DwmReady=$null;GpuWaitMs=$null;DwmWaitMs=$null;ElapsedMs=[int]$reveal.Groups[4].Value;Motion=$reveal.Groups[1].Value -eq 'true';Completed=$reveal.Groups[2].Value -eq 'true';Uncloaked=$reveal.Groups[3].Value -eq 'true';ReadyMs=[int]$reveal.Groups[4].Value}
    }
    if($gates.Count -ne 1 -or $completions.Count -ne 1){throw "Exact single gate/completion not found inside UTC capture interval for $($case.Stage)"}
    $done=[regex]::Match($completions[0].Text,'gpu_ready=(true|false) dwm_ready=(true|false) gpu_ms=(\d+) dwm_ms=(\d+) elapsed_ms=(\d+)')
    if(-not $done.Success){throw "Native gate evidence parse failure $($case.Stage)"}
    if($case.Stage -eq 'bd-prewarm-first-reopen-on' -and $deadlines.Count -eq 1 -and $releases.Count -eq 0){
        # Exact native timer-first path: expire() released the cloak and
        # cancelled this pending generation before the worker reported its
        # unsuccessful GPU wait. No handle_ready() release log is expected.
        # Do not invent an uncloak-success log; actual geometry must prove it.
        $readyMs=$deadlines[0].At-$gates[0].At
        $elapsed=[int]$done.Groups[5].Value
        if($readyMs -lt 550 -or $elapsed -lt 550 -or $deadlines[0].At -gt $completions[0].At -or
           [math]::Abs(($completions[0].At-$gates[0].At)-$elapsed) -gt 25 -or
           $done.Groups[1].Value -ne 'false' -or $done.Groups[2].Value -ne 'false' -or [int]$done.Groups[4].Value -ne 0 -or
           @($events|Where-Object {$_.Text -match 'resident uncloak failed'}).Count -gt 0){
            throw 'First hidden timer-first fallback did not match its exact canceled native completion.'
        }
        return [pscustomobject]@{
            Stage=$case.Stage;CaptureStartEpochMs=$case.MarkEpochMs;GateEpochMs=$gates[0].At;CompletionEpochMs=$completions[0].At
            ReleaseEpochMs=$null;DeadlineEpochMs=$deadlines[0].At;ReleaseKind='timer-first-deadline'
            GpuReady=$false;DwmReady=$false;GpuWaitMs=[int]$done.Groups[3].Value;DwmWaitMs=0;ElapsedMs=$elapsed
            Motion=$false;Completed=$false;Uncloaked=$null;ReadyMs=$readyMs
        }
    }
    if($releases.Count -ne 1 -or $deadlines.Count -ne 0){throw "Exact single release not found or unexpected deadline inside UTC capture interval for $($case.Stage)"}
    if($gates[0].At -gt $completions[0].At -or $completions[0].At -gt $releases[0].At){throw "Native gate events out of order in $($case.Stage)"}
    $reveal=[regex]::Match($releases[0].Text,'compositor_motion=(true|false) completed=(true|false) uncloak=(true|false) ready_ms=(\d+)')
    if(-not $reveal.Success){throw "Native gate release parse failure $($case.Stage)"}
    $readyMs=[int]$reveal.Groups[4].Value
    if([math]::Abs(($releases[0].At-$gates[0].At)-$readyMs) -gt 25){throw "Native gate elapsed time inconsistent with exact logged interval $($case.Stage)"}
    [pscustomobject]@{
        Stage=$case.Stage;CaptureStartEpochMs=$case.MarkEpochMs;GateEpochMs=$gates[0].At;CompletionEpochMs=$completions[0].At;ReleaseEpochMs=$releases[0].At;DeadlineEpochMs=$null;ReleaseKind='worker-first'
        GpuReady=($done.Groups[1].Value -eq 'true');DwmReady=($done.Groups[2].Value -eq 'true');GpuWaitMs=[int]$done.Groups[3].Value
        DwmWaitMs=[int]$done.Groups[4].Value;ElapsedMs=[int]$done.Groups[5].Value;Motion=($reveal.Groups[1].Value -eq 'true')
        Completed=($reveal.Groups[2].Value -eq 'true');Uncloaked=($reveal.Groups[3].Value -eq 'true');ReadyMs=$readyMs
    }
}

try {
    [OpenAnimationCapture]::ApplySettings([OpenAnimationCapture]::Both($true))
    $results['EnabledSettings']=[OpenAnimationCapture]::ReadSettings()
    # Explorer native positive control, exact unique synthetic folder HWND.
    Start-Process explorer.exe -ArgumentList ('/n,"{0}"' -f $fixture.FullName)
    $explorer=Wait-Until {$h=[OpenAnimationCapture]::Find(0,$fixture.Name,'CabinetWClass',$false);if($h -ne [IntPtr]::Zero){$h}} 'native Explorer control' 30
    $null=[OpenAnimationCapture]::ShowWindow($explorer,3)
    [OpenAnimationCapture]::Focus($explorer);Start-Sleep -Milliseconds 700
    Window-Evidence 'explorer-control' $explorer
    $null=[OpenAnimationCapture]::ShowWindow($explorer,6);Start-Sleep -Milliseconds 500
    try{Native-Show 'explorer-restore-on' $explorer 9}catch{
        if(-not $RapidCadence){throw}
        $results['ExplorerRestoreControlError']=$_.Exception.Message
        if($capture){try{$capture.Cancel()}catch{};$script:capture=$null}
    }
    $null=[OpenAnimationCapture]::ShowWindow($explorer,0);Start-Sleep -Milliseconds 500
    try{Native-Show 'explorer-show-on' $explorer 5}catch{
        if(-not $RapidCadence){throw}
        $results['ExplorerShowControlError']=$_.Exception.Message
        if($capture){try{$capture.Cancel()}catch{};$script:capture=$null}
    }
    $null=[OpenAnimationCapture]::ShowWindow($explorer,0)
    Start-Sleep -Milliseconds 1400
    Save-Background 'desktop-reference.png'

    $env:BD_OPEN_STATE=$state
    $env:BD_OPEN_FIXTURE=$fixture.FullName
    $seed=@'
import os,sqlite3
from pathlib import Path
p=Path(os.environ["BD_OPEN_STATE"]);p.parent.mkdir(parents=True,exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute("CREATE TABLE user_preferences (key TEXT PRIMARY KEY,value TEXT)")
    db.executemany("INSERT INTO user_preferences VALUES (?,?)",[("language","en"),("theme_mode","dark"),("view_mode","list"),("window_is_maximized","true"),("window_width","800"),("window_height","600"),("minimize_to_tray","true"),("startup_location","custom"),("startup_custom_path",os.environ["BD_OPEN_FIXTURE"]),("diagnostic_mode","true"),("hover_preview","false"),("show_preview_panel","false")])
'@
    $seedPath=Join-Path $fixture.FullName 'seed.py'
    [IO.File]::WriteAllText($seedPath,$seed,[Text.UTF8Encoding]::new($false));& python $seedPath
    if($LASTEXITCODE){throw 'Could not seed disposable startup profile.'}
    Remove-Item -LiteralPath $seedPath
    New-Capture 'bd-cold-on';$capture.Mark();$watch=[Diagnostics.Stopwatch]::StartNew()
    $app=Start-Process -FilePath $exe -ArgumentList @('--open-folder',('"{0}"' -f $fixture.FullName)) -WorkingDirectory (Split-Path $exe) -PassThru
    $capture.ObserveRoot($app.Id,[IntPtr]::Zero)
    $callMs=$watch.Elapsed.TotalMilliseconds;$appWindow=Wait-VisibleApp;$visibleMs=$watch.Elapsed.TotalMilliseconds
    $responseMs=-1;if([OpenAnimationCapture]::Responds($appWindow)){$responseMs=$capture.ElapsedSinceMark()}
    $null=Wait-FileMarker $appWindow;$markerMs=$capture.ElapsedSinceMark()
    Complete-Capture $callMs $visibleMs $markerMs $responseMs;Window-Evidence 'bd-cold-on' $appWindow
    Verify-StableInput 'bd-cold-on' $appWindow $watch
    if($RapidCadence){
        $coldDiagnostic=$results.Cases|Where-Object {$_.Stage -eq 'bd-cold-on'}
        $coldCopy=@($results.InputChecks|Where-Object {$_.Stage -eq 'bd-cold-on' -and $_.ActualFileCopy})
        if($coldDiagnostic.BlankChangedFrames -gt 0 -or $coldDiagnostic.VisibleRootSamples -lt 1 -or $coldDiagnostic.VisibleRootGeometryChanges -ne 0 -or $coldCopy.Count -ne 1 -or $coldCopy[0].CopySentCount -ne 1 -or $coldCopy[0].SelectionEvidence.SelectedPixels -lt .80){throw 'Initial actual cold fixture geometry/black/copy gate failed.'}
        Rapid-CadenceAcceptance;return
    }
    Park-Resident 'bd-hide-on-first';Start-ResidentReentry 'bd-resident-on'
    Park-Resident 'bd-hide-before-rapid'
    Rapid-ResidentCycle
    Start-ResidentReentry 'bd-after-rapid-reopen-on'
    Park-Resident 'bd-hide-on-before-shortcut'
    $null=[OpenAnimationCapture]::ShowWindow($explorer,5)
    [OpenAnimationCapture]::Focus($explorer);Start-Sleep -Milliseconds 1000
    Save-Background 'explorer-reference.png'
    Start-ResidentReentry 'bd-physical-shortcut-on' -PhysicalShortcut
    Park-Resident 'bd-hide-on-after-shortcut'
    # Actual installed login command (no simulated sign-out/sign-in). Verify
    # the exact held root HWND and a prepared hidden real Argus child.
    Stop-Process -Id $app.Id -Force; $null=$app.WaitForExit(10000)
    $appWindow=[IntPtr]::Zero;Start-Sleep -Milliseconds 500
    $app=Start-Process -FilePath $exe -ArgumentList '--resident-startup' -WorkingDirectory (Split-Path $exe) -PassThru
    $prewarm=[Diagnostics.Stopwatch]::StartNew();$samples=0;$child=[IntPtr]::Zero
    do {
        if($app.HasExited){throw 'Installed hidden login command unexpectedly exited.'}
        if([OpenAnimationCapture]::Pid([OpenAnimationCapture]::GetForegroundWindow()) -eq $app.Id){throw 'Hidden startup stole foreground.'}
        $h=[OpenAnimationCapture]::Find([uint32]$app.Id,'BD Explorer',$null,$true)
        if($h -ne [IntPtr]::Zero){
            if([OpenAnimationCapture]::IsWindowVisible($h)){throw 'Hidden startup exposed actual root HWND.'}
            $appWindow=$h;$child=[OpenAnimationCapture]::ArgusChild($h)
        }
        $samples++;Start-Sleep -Milliseconds 25
    }while($child -eq [IntPtr]::Zero -and $prewarm.Elapsed.TotalSeconds -lt 65)
    if($child -eq [IntPtr]::Zero -or -not [OpenAnimationCapture]::Hold($appWindow)){throw 'Exact installed hidden prewarm not confirmed.'}
    $settle=[Diagnostics.Stopwatch]::StartNew()
    while($settle.ElapsedMilliseconds -lt 1000){
        $samples++
        if($app.HasExited -or [OpenAnimationCapture]::IsWindowVisible($appWindow) -or [OpenAnimationCapture]::IsWindowVisible($child) -or -not [OpenAnimationCapture]::Hold($appWindow)){throw 'Prepared hidden login window unexpectedly showed.'}
        Start-Sleep -Milliseconds 25
    }
    $results['HiddenLogon']=[ordered]@{Samples=$samples;PreparedMs=$prewarm.ElapsedMilliseconds;Root=$appWindow.ToInt64();Argus=$child.ToInt64();ExactInitialHold=$true;ActualLoginCommand=$true;SignOutIn=$false}
    Window-Evidence 'bd-hidden-prewarm' $appWindow
    Start-ResidentReentry 'bd-prewarm-first-reopen-on'
    if([OpenAnimationCapture]::Hold($appWindow)){throw 'Native first reopen did not release exact visibility hold.'}
    Park-Resident 'bd-hidden-prewarm-first-hide';Start-ResidentReentry 'bd-prewarm-repeat-reopen-on'

    [OpenAnimationCapture]::ApplySettings([OpenAnimationCapture]::Both($false))
    $results['DisabledSettings']=[OpenAnimationCapture]::ReadSettings()
    Park-Resident 'bd-hide-off-first';Start-ResidentReentry 'bd-resident-off'
    Park-Resident 'bd-hide-off-before-cold'
    Stop-Process -Id $app.Id -Force; $null=$app.WaitForExit(10000)
    $appWindow=[IntPtr]::Zero;Start-Sleep -Milliseconds 500
    New-Capture 'bd-cold-off';$capture.Mark();$watch=[Diagnostics.Stopwatch]::StartNew()
    $app=Start-Process -FilePath $exe -ArgumentList @('--open-folder',('"{0}"' -f $fixture.FullName)) -WorkingDirectory (Split-Path $exe) -PassThru
    $capture.ObserveRoot($app.Id,[IntPtr]::Zero)
    $callMs=$watch.Elapsed.TotalMilliseconds;$appWindow=Wait-VisibleApp;$visibleMs=$watch.Elapsed.TotalMilliseconds
    $responseMs=-1;if([OpenAnimationCapture]::Responds($appWindow)){$responseMs=$capture.ElapsedSinceMark()}
    $null=Wait-FileMarker $appWindow;$markerMs=$capture.ElapsedSinceMark()
    Complete-Capture $callMs $visibleMs $markerMs $responseMs;Window-Evidence 'bd-cold-off' $appWindow
    Verify-StableInput 'bd-cold-off' $appWindow $watch
    Park-Resident 'bd-hide-off-final'
    $null=[OpenAnimationCapture]::ShowWindow($explorer,6);Start-Sleep -Milliseconds 500
    Native-Show 'explorer-restore-off' $explorer 9
    # Read the exact per-stage native gate logs before validating motion.
    $runtime=Join-Path $profile 'logs\diagnostic.log'
    if(-not (Test-Path -LiteralPath $runtime)){throw 'Opening native diagnostic log missing.'}
    $runtimeLines=Get-Content -LiteralPath $runtime
    $results['ResidentGateEvidence']=@()
    $results['FirstHiddenDeadlineFallback']=$null
    # Keep the exact real-pixel log/screenshots even if one assertion fails.
    foreach($stage in @('bd-cold-on','bd-resident-on','bd-after-rapid-reopen-on','bd-physical-shortcut-on','bd-prewarm-first-reopen-on','bd-prewarm-repeat-reopen-on','bd-resident-off','bd-cold-off')){
        $case=@($results.Cases|Where-Object {$_.Stage -eq $stage})
        if($case.Count -ne 1 -or $case[0].FirstNonblankContentMs -lt 0 -or $case[0].MarkToFirstNearFinalMs -lt 0 -or $case[0].NativeResponseMs -lt 0){throw "No real visible app content for $stage"}
        if($case[0].BlankChangedFrames -gt 0){throw "Captured solid-black opening client in $stage"}
        $geometry=$results.Windows|Where-Object {$_.Stage -eq $stage}
        if($case[0].VisibleRootSamples -lt 1 -or $case[0].VisibleRootGeometryChanges -ne 0 -or $case[0].ObservedRootHwnd -ne $geometry.Hwnd){throw "Exact native root/client geometry during actual opening not verified: $stage"}
        if($stage -notlike 'bd-cold-*' -and $case[0].ActualForegroundMs -lt 0){throw "Native actual resident foreground was not verified: $stage"}
        $dimInterval=$case[0].MarkToFirstNearFinalMs-$case[0].FirstNonblankContentMs
        if($dimInterval -gt 750){throw "Opening stayed non-final beyond bounded ready/fade interval in $stage ($dimInterval ms)"}
        $fallback=$false
        if($stage -notlike 'bd-cold-*'){
            $trace=Get-ResidentGateEvidence $case[0] $runtimeLines
            $results['ResidentGateEvidence']+=@($trace)
            $tolerance=[math]::Max(80.0,3*$case[0].MedianIntervalMs)
            if($stage -eq 'bd-prewarm-first-reopen-on' -and -not $trace.Completed){
                # Only this first hidden-logon root may explicitly fail open
                # after the real GPU work exhausts the unchanged 550ms budget.
                # It must be completely visible, opaque, responsive, same
                # HWND/PID/maximized geometry, and actually copy the file.
                $geometry=$results.Windows|Where-Object {$_.Stage -eq $stage}
                $repeat=$results.Windows|Where-Object {$_.Stage -eq 'bd-prewarm-repeat-reopen-on'}
                $workerDeadline=$trace.ReleaseKind -eq 'worker-first' -and $trace.GpuReady -and $trace.Uncloaked
                $timerDeadline=$trace.ReleaseKind -eq 'timer-first-deadline' -and -not $trace.GpuReady -and $null -eq $trace.Uncloaked
                $fallback=($workerDeadline -or $timerDeadline) -and -not $trace.DwmReady -and $trace.DwmWaitMs -eq 0 -and
                    -not $trace.Motion -and $trace.ElapsedMs -ge 550 -and
                    $trace.ReadyMs -ge 550 -and $trace.ReadyMs -le (550+$tolerance) -and
                    $case[0].CoherentOpeningFrames -eq 0 -and $case[0].CenteredOpeningFrames -eq 0 -and $geometry.Hwnd -eq $results.HiddenLogon.Root -and
                    $geometry.Hwnd -eq $repeat.Hwnd -and $geometry.Pid -eq $repeat.Pid -and
                    $geometry.Cloak -eq 0 -and $geometry.Maximized -and (($geometry.Size -join 'x') -eq ($repeat.Size -join 'x'))
                if(-not $fallback){throw 'First hidden reopen did not demonstrate the exact bounded, opaque deadline fallback.'}
                $results['FirstHiddenDeadlineFallback']=@{Trace=$trace;ActualContentMs=$case[0].FirstNonblankContentMs;NativeForegroundMs=$case[0].ActualForegroundMs;BlackFrames=$case[0].BlankChangedFrames;Geometry=$geometry;MotionObserved=$false}
                Write-Host 'First hidden-logon reveal: explicit native deadline fallback, not an animation pass.'
            }else{
                if(-not (($trace.ReleaseKind -eq 'retained-composed' -or ($trace.GpuReady -and $trace.DwmReady)) -and $trace.Completed -and $trace.Uncloaked -and $trace.ReadyMs -lt 550)){throw "Native completed-gate evidence failed for $stage"}
                if(($stage -like '*-on') -ne $trace.Motion){throw "Native trace motion mismatch for $stage"}
            }
        }
        if($stage -like '*-on' -and -not $fallback){
            if($case[0].CoherentOpeningFrames -lt 1 -or $case[0].CenteredOpeningFrames -lt 1){throw "Missing real centered inset AND intermediate content opacity in $stage"}
            if($dimInterval -gt (250+[math]::Max(80,3*$case[0].MedianIntervalMs))){throw "Actual visual transition exceeded approved 250ms plus capture tolerance in $stage"}
        }
        if($stage -like '*-off' -and ($case[0].CoherentOpeningFrames -ne 0 -or $case[0].CenteredOpeningFrames -ne 0)){throw "Unexpected visual transition with OS animation off in $stage"}
        $input=@($results.InputChecks|Where-Object {$_.Stage -eq $stage -and $_.ActualFileCopy})
        if($input.Count -ne 1 -or $input[0].CopySentCount -ne 1 -or $input[0].BeforeSelectedPixels -ge 0.80 -or $input[0].SelectionEvidence.SelectedPixels -lt 0.80){throw "Real selected-row singleton clipboard input not verified for $stage"}
        if($fallback){$results.FirstHiddenDeadlineFallback['ActualInput']=$input[0]}
        Write-Host ("Opening $stage nonblank=$($case[0].FirstNonblankContentMs)ms final=$($case[0].MarkToFirstNearFinalMs)ms animationFrames=$($case[0].CoherentOpeningFrames) centeredFrames=$($case[0].CenteredOpeningFrames) black=0")
    }
    if(-not $results.Shortcut.PhysicalClick -or -not $results.HiddenLogon.ExactInitialHold -or -not $results.RapidCycle.SameRootPid){throw 'Actual shortcut, rapid physical close and hidden prewarm evidence missing.'}
    $rapid=$results.RapidCycle
    $cancel=@(foreach($line in $runtimeLines){
        $motion=[regex]::Match($line,'visual motion input cancelled hwnd=(\d+) msg=0x([0-9A-F]+) age_ms=(\d+)')
        $when=[regex]::Match($line,'captured_at_epoch_ms=(\d+)')
        if($motion.Success -and $when.Success -and [long]$motion.Groups[1].Value -eq $rapid.SameRootHwnd){
            $relative=[long]$when.Groups[1].Value-$rapid.MarkEpochMs
            if($relative -ge ($rapid.ActualPhysicalXMs-15) -and $relative -le ($rapid.ActualRawHiddenMs+100)){
                [pscustomobject]@{RelativeMs=$relative;MessageHex=$motion.Groups[2].Value;AgeMs=[int]$motion.Groups[3].Value}
            }
        }
    })
    $rapid['ActualInputCancel']=$cancel
    if($cancel.Count -ne 1 -or $cancel[0].AgeMs -ge 250 -or $cancel[0].MessageHex -notin @('201','A1','203','A3')){throw 'Actual physical rapid X did not cancel the still-active 250ms visual.'}
    if(@($runtimeLines|Where-Object {$_ -match '\[OPENING\] (cold|resident) compositor_motion=true' -and $_ -notmatch 'effect_ms=250'}).Count -ne 0 -or
       @($runtimeLines|Where-Object {$_ -match '\[OPENING\] (cold|resident) compositor_motion=false(?! completed=false)' -and $_ -notmatch 'effect_ms=0'}).Count -ne 0){throw 'Native reveal did not use the approved 250ms preset or OS-off 0ms.'}

    # Native compositor transition proof: capture allows real temporal sampling
    # and actual pixels. A black screen must not count as animation. Require
    # warm normal reopen to show at least one coherent real-color frame; also
    # preserve screenshots for human inspection of the subjective effect.
    $positive=$results.Cases|Where-Object {$_.Stage -eq 'explorer-restore-on'}
    $coldOn=$results.Cases|Where-Object {$_.Stage -eq 'bd-cold-on'}
    $coldOff=$results.Cases|Where-Object {$_.Stage -eq 'bd-cold-off'}
    $warmOn=$results.Cases|Where-Object {$_.Stage -eq 'bd-resident-on'}
    $warmOff=$results.Cases|Where-Object {$_.Stage -eq 'bd-resident-off'}
    $nativeClose=$results.Cases|Where-Object {$_.Stage -eq 'bd-hide-on-first'}
    if($positive.TransitionalFrames -lt 1){throw 'Native Explorer animation positive control unavailable.'}
    if($nativeClose.TransitionalFrames -lt 1){throw 'Existing native close animation not sampled.'}
    if($coldOn.CoherentOpeningFrames -lt 1 -or $warmOn.CoherentOpeningFrames -lt 1){throw 'No real intermediate content colors during animation-enabled cold/resident opening.'}
    if($coldOff.CoherentOpeningFrames -gt 0 -or $warmOff.CoherentOpeningFrames -gt 0){throw 'Unexpected opacity transition with Windows animations disabled.'}
    # The repeat after hidden login and the subsequent OFF reopen use the same
    # resident PID/fixture/geometry and the same stable-desktop dwell. Report
    # and guard the real first-content onset, not the intentionally later end
    # of the 250ms effect. Keep a few sampling intervals for runner noise.
    $pairedOn=$results.Cases|Where-Object {$_.Stage -eq 'bd-prewarm-repeat-reopen-on'}
    $difference=$pairedOn.FirstNonblankContentMs-$warmOff.FirstNonblankContentMs
    $samplingTolerance=[math]::Max(80.0,3*[math]::Max($pairedOn.MedianIntervalMs,$warmOff.MedianIntervalMs))
    $settledMatch=[OpenAnimationCapture]::SettledMatch((Join-Path $out.FullName 'bd-prewarm-repeat-reopen-on-steady.png'),(Join-Path $out.FullName 'bd-resident-off-steady.png'))
    $results['PairedResidentComparison']=[ordered]@{OnFirstContentMs=$pairedOn.FirstNonblankContentMs;OffFirstContentMs=$warmOff.FirstNonblankContentMs;DifferenceMs=$difference;SamplingToleranceMs=$samplingTolerance;SettledFullOpacityMatch=$settledMatch}
    if($difference -gt $samplingTolerance){throw "Resident first usable content delayed beyond sample tolerance ($difference ms)"}
    if($settledMatch -lt 0.85){throw "Settled ON root differs materially from normal opaque OFF fixture (match=$settledMatch)"}
    # Compare to the exact failed predecessor on the same Windows Server
    # 2025 / WARP / 96-DPI maximized fixture. The predecessor's old nonblank
    # detector counted darkening desktop as content; spatial replay of its
    # archived screenshots yielded these actual app-content timestamps.
    # Keep three sampling intervals for actual runner jitter; report absolute
    # values independently from the stronger same-session ON/OFF comparison.
    $old=@{'bd-resident-on'=321.6;'bd-after-rapid-reopen-on'=316.7;'bd-physical-shortcut-on'=768.6;'bd-prewarm-repeat-reopen-on'=309.8;'bd-resident-off'=300.9}
    $results['FailedPredecessorComparison']=@()
    foreach($stage in $old.Keys){
        $case=$results.Cases|Where-Object {$_.Stage -eq $stage}
        $tol=[math]::Max(80.0,3*[math]::Max(37.1,$case.MedianIntervalMs))
        $delta=$case.FirstNonblankContentMs-$old[$stage]
        $results['FailedPredecessorComparison']+=@{Stage=$stage;OldActualContentMs=$old[$stage];NewActualContentMs=$case.FirstNonblankContentMs;DeltaMs=$delta;ToleranceMs=$tol}
        if($delta -gt $tol){throw "Actual resident content onset slowed relative to failed predecessor: $stage ($delta ms)"}
    }
    # Check the product's own exact native fence/DWM readiness, not just pixel
    # movement from a window-manager geometry change. Diagnostics opted in above.
    $workerFallbacks=if($null -ne $results.FirstHiddenDeadlineFallback -and $results.FirstHiddenDeadlineFallback.Trace.ReleaseKind -eq 'worker-first'){1}else{0}
    $timerFallbacks=if($null -ne $results.FirstHiddenDeadlineFallback -and $results.FirstHiddenDeadlineFallback.Trace.ReleaseKind -eq 'timer-first-deadline'){1}else{0}
    if(@($runtimeLines|Where-Object {$_ -match '\[OPENING\] resident compositor_motion=false completed=false'}).Count -ne $workerFallbacks -or
       @($runtimeLines|Where-Object {$_ -match '\[OPENING\] resident ready gate deadline; failed open'}).Count -ne $timerFallbacks){throw 'Unexpected additional native gate fallback.'}
    if(@($runtimeLines|Where-Object {$_ -match '\[OPENING\] cold compositor_motion=true'}).Count -lt 1 -or
       @($runtimeLines|Where-Object {$_ -match '\[OPENING\] resident compositor_motion=true'}).Count -lt 1 -or
       @($runtimeLines|Where-Object {$_ -match '\[OPENING\] cold compositor_motion=false'}).Count -lt 1 -or
       @($runtimeLines|Where-Object {$_ -match '\[OPENING\] resident compositor_motion=false completed=true uncloak=true'}).Count -lt 1 -or
       @($runtimeLines|Where-Object {$_ -match '\[OPENING\] resident (completion gpu_ready=true dwm_ready=true|compositor_motion=.*retained=true)'}).Count -lt 5){throw 'Expected genuine native completed reveal and OS-disabled fallback on this supported fixture.'}
    Write-Host 'Actual centered opening silhouette and opacity, unchanged native geometry, rapid real-input cancellation, native responsiveness, no solid black frames, physical shortcut, hidden resident login command, repeated same-HWND restore, OS animation off/on and original close verified.'
} catch {
    $results.Error=$_.Exception.Message;throw
} finally {
    if($capture){try{$capture.Cancel()}catch{}}
    try{
        if($app -and -not $app.HasExited){Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue}
        if($explorer -ne [IntPtr]::Zero){$null=[OpenAnimationCapture]::PostMessageW($explorer,0x10,[IntPtr]::Zero,[IntPtr]::Zero)}
    } finally {
        [OpenAnimationCapture]::ApplySettings($original)
        $results.SettingsRestored=$true
        $results|ConvertTo-Json -Depth 9|Set-Content -LiteralPath (Join-Path $out.FullName 'opening-animation.json') -Encoding UTF8
        if(Test-Path (Join-Path $profile 'logs\diagnostic.log')){Copy-Item -LiteralPath (Join-Path $profile 'logs\diagnostic.log') -Destination $out.FullName}
    }
}
