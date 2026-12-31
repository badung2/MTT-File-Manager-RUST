# Actual physical-button / desktop-pixel smoke, on disposable Windows Actions only.
param([Parameter(Mandatory=$true)][string]$Exe,
      [Parameter(Mandatory=$true)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
if($env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP) {throw 'Disposable CI desktop only.'}
if([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA'){throw 'STA required.'}
$Exe=(Resolve-Path -LiteralPath $Exe).Path
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$OutputDirectory=(Resolve-Path -LiteralPath $OutputDirectory).Path
Add-Type -AssemblyName @('System.Drawing','System.Windows.Forms')
Add-Type -ReferencedAssemblies System.Drawing @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
public static class DemoProof {
    [StructLayout(LayoutKind.Sequential)] public struct Rect {public int Left,Top,Right,Bottom;}
    [StructLayout(LayoutKind.Sequential)] private struct Point {public int X,Y;}
    [StructLayout(LayoutKind.Sequential)] private struct AnimationInfo {public uint Size;public int MinAnimate;}
    public sealed class Settings {public bool Client,Minimize;}
    [DllImport("user32.dll")] private static extern bool SystemParametersInfoW(uint a,uint p,ref int v,uint f);
    [DllImport("user32.dll")] private static extern bool SystemParametersInfoW(uint a,uint p,ref AnimationInfo v,uint f);
    [DllImport("user32.dll")] private static extern bool SystemParametersInfoW(uint a,uint p,IntPtr v,uint f);
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
    private delegate bool EnumProc(IntPtr hwnd,IntPtr lParam);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumProc callback,IntPtr data);
    [DllImport("user32.dll")] private static extern bool EnumChildWindows(IntPtr root,EnumProc callback,IntPtr data);
    [DllImport("user32.dll",CharSet=CharSet.Unicode,ExactSpelling=true)] private static extern int GetWindowTextW(IntPtr hwnd,StringBuilder text,int cap);
    [DllImport("user32.dll",CharSet=CharSet.Unicode,ExactSpelling=true)] private static extern int GetClassNameW(IntPtr hwnd,StringBuilder text,int cap);
    private static string Text(IntPtr hwnd,bool cls){
        var s=new StringBuilder(1024);if(cls)GetClassNameW(hwnd,s,s.Capacity);else GetWindowTextW(hwnd,s,s.Capacity);return s.ToString();
    }
    public static IntPtr Find(uint pid,string cls){
        IntPtr result=IntPtr.Zero;EnumWindows((hwnd,unused)=>{
            if(Pid(hwnd)==pid&&Text(hwnd,true)==cls){result=hwnd;return false;}return true;
        },IntPtr.Zero);return result;
    }
    public static string[] InspectOwned(uint pid,string output){
        var lines=new List<string>();int index=0;
        EnumWindows((hwnd,unused)=>{
            if(Pid(hwnd)!=pid)return true;
            lines.Add("HWND="+hwnd+" class="+Text(hwnd,true)+" visible="+IsWindowVisible(hwnd)+" caption="+Text(hwnd,false));
            EnumChildWindows(hwnd,(child,unused2)=>{
                if(Pid(child)==pid)lines.Add("  child class="+Text(child,true)+" caption="+Text(child,false));return true;
            },IntPtr.Zero);
            if(IsWindowVisible(hwnd)&&Cloak(hwnd)==0){
                try{using(var b=Picture(Bounds(hwnd)))b.Save(Path.Combine(output,"owned-window-"+(++index)+".png"),ImageFormat.Png);}catch(Exception ex){lines.Add("  capture: "+ex.Message);}
            }
            return true;
        },IntPtr.Zero);return lines.ToArray();
    }
    [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr h,int id);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr h,out Rect r);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr h,out uint p);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] private static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out Point p);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(Point p);
    [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr h,uint flag);
    [DllImport("user32.dll")] private static extern void mouse_event(uint f,uint x,uint y,int d,UIntPtr e);
    [DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr h,uint msg,IntPtr w,IntPtr l);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr h,int attr,out int v,int size);
    public static Settings Read() {
        int v=0;var a=new AnimationInfo{Size=(uint)Marshal.SizeOf(typeof(AnimationInfo))};
        if(!SystemParametersInfoW(0x1042,0,ref v,0)||!SystemParametersInfoW(0x48,a.Size,ref a,0))throw new Exception("Cannot read OS motion");
        return new Settings{Client=v!=0,Minimize=a.MinAnimate!=0};
    }
    public static void Apply(Settings s) {
        var a=new AnimationInfo{Size=(uint)Marshal.SizeOf(typeof(AnimationInfo)),MinAnimate=s.Minimize?1:0};
        if(!SystemParametersInfoW(0x1043,0,new IntPtr(s.Client?1:0),2)||!SystemParametersInfoW(0x49,a.Size,ref a,2))throw new Exception("Cannot set session motion");
        var actual=Read();if(actual.Client!=s.Client||actual.Minimize!=s.Minimize)throw new Exception("Motion setting mismatch");
    }
    public static Settings Both(bool enabled){return new Settings{Client=enabled,Minimize=enabled};}
    public static int Cloak(IntPtr h){int v;return DwmGetWindowAttribute(h,14,out v,4)==0?v:-1;}
    public static uint Pid(IntPtr h){uint p;GetWindowThreadProcessId(h,out p);return p;}
    public static Rect Bounds(IntPtr h){Rect r;if(!GetWindowRect(h,out r))throw new Exception("No bounds");return r;}
    public static bool Same(Rect a,Rect b){return a.Left==b.Left&&a.Top==b.Top&&a.Right==b.Right&&a.Bottom==b.Bottom;}
    public static void Click(IntPtr root,int x,int y,Action mark){
        if(!SetCursorPos(x,y))throw new Exception("Cannot position pointer");
        Point p;if(!GetCursorPos(out p)||p.X!=x||p.Y!=y||GetAncestor(WindowFromPoint(p),2)!=root)throw new Exception("Unexpected physical click target");
        mouse_event(2,0,0,0,UIntPtr.Zero);
        if(mark!=null)mark();
        mouse_event(4,0,0,0,UIntPtr.Zero);
    }
    public static Bitmap Picture(Rect r){
        var b=new Bitmap(r.Right-r.Left,r.Bottom-r.Top,PixelFormat.Format32bppArgb);
        try{using(var g=Graphics.FromImage(b))g.CopyFromScreen(r.Left,r.Top,0,0,b.Size);return b;}catch{b.Dispose();throw;}
    }
    public sealed class Frame:IDisposable {
        public double Ms;public bool Visible;public int Cloak;public Rect Bounds;public Bitmap Image;
        public void Dispose(){if(Image!=null)Image.Dispose();}
    }
    public sealed class Sample {
        public double Ms,Center,Left,Right;public bool Visible,SameBounds;public int Cloak;public double Black;
    }
    public sealed class Capture:IDisposable {
        readonly IntPtr hwnd;readonly Rect rect;readonly Stopwatch clock=Stopwatch.StartNew();
        readonly List<Frame> frames=new List<Frame>();Thread worker;volatile bool stop;Exception failure;long marked=-1;
        public Capture(IntPtr h){hwnd=h;rect=Bounds(h);}
        public void Start(){worker=new Thread(()=>{
            SetThreadDpiAwarenessContext(new IntPtr(-4));
            try{while(!stop&&frames.Count<70) {
                var f=new Frame{Ms=clock.Elapsed.TotalMilliseconds,Visible=IsWindowVisible(hwnd),Cloak=DemoProof.Cloak(hwnd),Bounds=DemoProof.Bounds(hwnd)};
                f.Image=Picture(rect);frames.Add(f);Thread.Sleep(2);
            }}catch(Exception ex){failure=ex;}
        });worker.IsBackground=true;worker.Start();}
        public void Mark(){Interlocked.Exchange(ref marked,clock.ElapsedTicks);}
        public void Finish(){stop=true;if(worker!=null){worker.Join();worker=null;}if(failure!=null)throw failure;if(marked<0)throw new Exception("No physical input mark");}
        public Sample[] SaveAnalyze(string output,string name,Bitmap desktop,Bitmap settled){
            var result=new List<Sample>();double mark=marked*1000.0/Stopwatch.Frequency;
            int w=desktop.Width,h=desktop.Height;
            foreach(var f in frames){
                double t=f.Ms-mark;if(t<0||t>640)continue;
                double black=0,count=0;
                double center=Region(f.Image,desktop,settled,w*2/5,h*76/100,w*3/5,h*86/100,ref black,ref count);
                // x=5..9 remains outside a 0.9625-centered root near the beginning.
                double left=Region(f.Image,desktop,settled,5,h/4,10,h*3/4,ref black,ref count);
                double right=Region(f.Image,desktop,settled,w-10,h/4,w-5,h*3/4,ref black,ref count);
                var s=new Sample{Ms=t,Center=center,Left=left,Right=right,Black=count>0?black/count:0,Visible=f.Visible,Cloak=f.Cloak,SameBounds=Same(f.Bounds,rect)};
                result.Add(s);
                // Keep actual compositor images, not rendered reproductions.
                f.Image.Save(Path.Combine(output,name+"-"+result.Count.ToString("D2")+".png"),ImageFormat.Png);
            }
            return result.ToArray();
        }
        static double Region(Bitmap actual,Bitmap bg,Bitmap target,int left,int top,int right,int bottom,ref double black,ref double count){
            var values=new List<double>();
            for(int y=top;y<bottom;y+=5)for(int x=left;x<right;x+=3){
                var a=actual.GetPixel(x,y);var b=bg.GetPixel(x,y);var c=target.GetPixel(x,y);
                double r=c.R-b.R,g=c.G-b.G,d=c.B-b.B,denom=r*r+g*g+d*d;
                if(denom<2500)continue;
                values.Add(((a.R-b.R)*r+(a.G-b.G)*g+(a.B-b.B)*d)/denom);
                if(a.R<9&&a.G<9&&a.B<9)black++;count++;
            }
            if(values.Count<10)throw new Exception("Missing contrasting fixture pixels");
            values.Sort();return values[values.Count/2];
        }
        public void Dispose(){stop=true;if(worker!=null)worker.Join();foreach(var f in frames)f.Dispose();}
    }
}
'@
function Wait-For([scriptblock]$Condition,[string]$Failure,[int]$Milliseconds=8000) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {if(& $Condition){return};Start-Sleep -Milliseconds 20} while($clock.ElapsedMilliseconds -lt $Milliseconds)
    throw $Failure
}
function Click-Root([IntPtr]$Root,[int]$X,[int]$Y,[DemoProof+Capture]$Capture) {
    [DemoProof]::Click($Root,$X,$Y,[Action]{$Capture.Mark()})
}
$records=@();$failure=$null;$p=$null;$backdrop=$null;$startupDiagnostics=@();$saved=[DemoProof]::Read()
[DemoProof]::SetThreadDpiAwarenessContext([IntPtr](-4)) | Out-Null
try {
    [DemoProof]::Apply([DemoProof]::Both($true))
    # Controlled synthetic background, never capture a real desktop or private files.
    $backdrop=New-Object Windows.Forms.Form
    $backdrop.FormBorderStyle='None';$backdrop.StartPosition='Manual'
    $backdrop.Bounds=[Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $backdrop.BackColor=[Drawing.Color]::FromArgb(110,142,176);$backdrop.ShowInTaskbar=$false
    $backdrop.Show();[Windows.Forms.Application]::DoEvents()
    $p=Start-Process -FilePath $Exe -PassThru
    $controller=[IntPtr]::Zero;$preview=[IntPtr]::Zero
    # Enumerate by our exact child PID/class. Passing a PowerShell null to
    # FindWindowW's managed string can marshal an empty title instead.
    Wait-For {
        if($p.HasExited){throw "Demo process exited during initialization: $($p.ExitCode)"}
        $script:controller=[DemoProof]::Find([uint32]$p.Id,'BDMotionDemoController')
        $script:preview=[DemoProof]::Find([uint32]$p.Id,'BDMotionDemoPreview')
        $script:controller -ne [IntPtr]::Zero -and $script:preview -ne [IntPtr]::Zero -and [DemoProof]::Pid($script:controller) -eq $p.Id -and [DemoProof]::Pid($script:preview) -eq $p.Id -and [DemoProof]::IsWindowVisible($script:controller)
    } 'Exact demo windows unavailable.' 15000
    $r=[DemoProof]::Bounds($preview)
    if([DemoProof]::IsWindowVisible($preview)){throw 'Preview should begin hidden.'}
    foreach($mode in @(1001,1002,1003,1002)){
        $off=$records.Count -eq 3
        if($off){[DemoProof]::Apply([DemoProof]::Both($false))}
        $stage=if($off){'off'}else{('ABC'[$mode-1001]).ToString()}
        [DemoProof]::SetForegroundWindow($controller) | Out-Null
        Wait-For {[DemoProof]::GetForegroundWindow() -eq $controller} 'Demo controller not foreground.'
        Start-Sleep -Milliseconds 380
        $button=[DemoProof]::GetDlgItem($controller,$mode)
        if($button -eq [IntPtr]::Zero){throw 'Missing actual button.'}
        $b=[DemoProof]::Bounds($button)
        # Move onto the controller before taking baseline; its static content
        # is excluded by the synthetic right-edge and central sampling regions.
        $desktop=[DemoProof]::Picture($r);$desktop.Save((Join-Path $OutputDirectory "$stage-before.png"))
        $open=[DemoProof+Capture]::new($preview)
        $steady=$null;$close=$null;$after=$null
        try {
            $open.Start();Start-Sleep -Milliseconds 70
            Click-Root $controller ([int](($b.Left+$b.Right)/2)) ([int](($b.Top+$b.Bottom)/2)) $open
            Wait-For {[DemoProof]::IsWindowVisible($preview) -and [DemoProof]::Cloak($preview) -eq 0 -and [DemoProof]::GetForegroundWindow() -eq $preview} "Preview $stage did not reveal."
            Start-Sleep -Milliseconds 600;$open.Finish()
            $steady=[DemoProof]::Picture($r);$steady.Save((Join-Path $OutputDirectory "$stage-steady.png"))
            $samples=@($open.SaveAnalyze($OutputDirectory,$stage,$desktop,$steady))
            if($samples.Count -lt 3){throw "Too few actual frames $stage"}
            $partial=@($samples | Where-Object {$_.Center -gt .12 -and $_.Center -lt .95})
            $inset=@($partial | Where-Object {($_.Center-$_.Right) -gt .12})
            $fullEdge=@($partial | Where-Object {[Math]::Abs($_.Center-$_.Right) -lt .15})
            $black=@($samples | Where-Object {$_.Black -gt .8})
            $near=@($samples | Where-Object {$_.Center -gt .94 -and $_.Right -gt .94})
            $moving=@($samples | Where-Object {-not $_.SameBounds})
            $record=[ordered]@{Stage=$stage;On=(-not $off);OpeningFrames=$samples;Partial=$partial.Count;Inset=$inset.Count;FullEdge=$fullEdge.Count;Black=$black.Count;NearFinal=$near.Count;ChangedHwndBounds=$moving.Count;NativeCloseFrames=@()}
            $records+= $record
            if($black.Count -or -not $near.Count -or $moving.Count){throw "Black, missing settled content or resized HWND in $stage."}
            if(-not $off -and $mode -eq 1001 -and -not $fullEdge.Count){throw 'A lacks actual full-size intermediate fade.'}
            if(-not $off -and $mode -ne 1001 -and -not $inset.Count){throw "$stage lacks actual inset intermediate frame."}
            if($off -and ($partial.Count -or $inset.Count)){throw 'Animation-off produced an intermediate motion frame.'}
            $close=[DemoProof+Capture]::new($preview);$close.Start();Start-Sleep -Milliseconds 70
            Click-Root $preview ($r.Right-23) ($r.Top+22) $close
            Wait-For {-not [DemoProof]::IsWindowVisible($preview)} 'Actual X did not hide preview.'
            Start-Sleep -Milliseconds 600;$close.Finish()
            $after=[DemoProof]::Picture($r);$after.Save((Join-Path $OutputDirectory "$stage-after-close.png"))
            $closeSamples=@($close.SaveAnalyze($OutputDirectory,"$stage-native-close",$after,$steady))
            $record.NativeCloseFrames=$closeSamples
            $record['NativeClosePartial']=@($closeSamples | Where-Object {$_.Center -gt .12 -and $_.Center -lt .95}).Count
            $record['PhysicalClose']=$true
            Write-Host ("{0}: actual frames={1}, partial={2}, inset={3}, black={4}, native close partial={5}" -f $stage,$samples.Count,$partial.Count,$inset.Count,$black.Count,$record.NativeClosePartial)
        }finally{
            $open.Dispose();$desktop.Dispose();if($steady){$steady.Dispose()};if($close){$close.Dispose()};if($after){$after.Dispose()}
        }
    }
    if(-not [DemoProof]::PostMessageW($controller,0x10,[IntPtr]::Zero,[IntPtr]::Zero)){throw 'Could not close own controller.'}
    if(-not $p.WaitForExit(5000)){throw 'Demo process did not exit.'}
    if($p.ExitCode -ne 0){throw "Demo exited $($p.ExitCode)"}
}catch{
    $failure=$_.Exception.Message
    if($p -and -not $p.HasExited){
        $startupDiagnostics=@([DemoProof]::InspectOwned([uint32]$p.Id,$OutputDirectory))
        $startupDiagnostics | ForEach-Object {Write-Host $_}
    }
    Write-Error -Message $failure -ErrorAction Continue
}
finally {
    if($p -and -not $p.HasExited){$p.Kill();$p.WaitForExit()}
    if($backdrop){$backdrop.Close();$backdrop.Dispose()}
    [DemoProof]::Apply($saved)
    $restored=[DemoProof]::Read()
    [ordered]@{Sha256=(Get-FileHash -LiteralPath $Exe -Algorithm SHA256).Hash;Stages=$records;Failure=$failure;OwnedWindowDiagnostics=$startupDiagnostics;MotionRestored=($restored.Client -eq $saved.Client -and $restored.Minimize -eq $saved.Minimize);ProcessExited=($p -and $p.HasExited)} | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $OutputDirectory 'result.json') -Encoding UTF8
}
if($failure){throw $failure}
