# Disposable CI only. Observe real desktop pixels, not the application's
# render/log claims. Included only by the focused workspace proof.
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'Disposable CI only.' }
Add-Type -ReferencedAssemblies System.Drawing @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Threading;
using System.IO;

public sealed class CloakDiagnosticPixels : IDisposable {
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct Point { public int X, Y; }
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out Rect r);
    [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h, ref Point p);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h,int attribute,out int value,int size);

    public sealed class Observation {
        public double Ms, EndMs, OldScore, NewScore;
        public bool Visible;
        public string Evidence, Frame;
    }
    public sealed class Result {
        public int OldWitnesses, NewWitnesses, VisibleFrames, OldFrames, NewFrames, UnidentifiedFrames, BlackFrames;
        public double MaximumVisibleGapMs, PreVisibleGapMs=-1, FirstVisibleMs=-1, FirstAuthenticMs=-1;
        public string FirstAuthentic, Stage;
        public Observation[] Samples;
    }
    struct Witness { public int X,Y,NX,NY,Delta; }
    sealed class Frame { public Observation Observation; public Bitmap Pixels; }
    readonly IntPtr hwnd; readonly uint pid; readonly Rectangle bounds;
    readonly string directory, stage;
    readonly List<Frame> frames=new List<Frame>();
    readonly List<Witness> oldPoints,newPoints;
    readonly ManualResetEventSlim ready=new ManualResetEventSlim();
    readonly Thread worker;
    volatile bool stop, marked;
    long mark;
    Exception failure;

    static Rectangle Bounds(IntPtr h) {
        Rect r; Point p=new Point();
        if(!GetClientRect(h,out r)||!ClientToScreen(h,ref p))
            throw new InvalidOperationException("Cannot locate native workspace client.");
        return new Rectangle(p.X,p.Y,r.Right-r.Left,r.Bottom-r.Top);
    }
    bool Visible() {
        uint owner; GetWindowThreadProcessId(hwnd,out owner);
        if(owner!=pid) throw new InvalidOperationException("Workspace HWND identity changed.");
        int cloak;
        return IsWindowVisible(hwnd)&&!IsIconic(hwnd)&&
               DwmGetWindowAttribute(hwnd,14,out cloak,4)==0&&cloak==0;
    }
    static Bitmap Capture(Rectangle r) {
        Bitmap b=new Bitmap(r.Width,r.Height,PixelFormat.Format32bppRgb);
        try { using(Graphics g=Graphics.FromImage(b)) g.CopyFromScreen(r.Location,System.Drawing.Point.Empty,b.Size); return b; }
        catch { b.Dispose(); throw; }
    }
    public static void SaveReference(IntPtr h, string path) {
        SetThreadDpiAwarenessContext(new IntPtr(-4));
        using(Bitmap b=Capture(Bounds(h))) b.Save(path,ImageFormat.Png);
    }

    CloakDiagnosticPixels(IntPtr h,uint process,string dst,string label,
        string oldPath,string newPath,int left,int top,int right,int bottom) {
        hwnd=h; pid=process; directory=dst; stage=label; bounds=Bounds(h);
        if(!Visible()) throw new InvalidOperationException("Reference must be from the actual visible workspace.");
        using(Bitmap a=new Bitmap(oldPath)) using(Bitmap b=new Bitmap(newPath)) {
            if(a.Size!=bounds.Size||b.Size!=bounds.Size) throw new InvalidOperationException("Workspace references changed dimensions.");
            var r=Rectangle.Intersect(new Rectangle(3,3,bounds.Width-6,bounds.Height-6),Rectangle.FromLTRB(left,top,right,bottom));
            int[] old=Read(a), fresh=Read(b);
            oldPoints=MakePoints(old,fresh,r);newPoints=MakePoints(fresh,old,r);
            if(oldPoints.Count<40||newPoints.Count<40||
               Score(old,oldPoints)<.8||Score(fresh,newPoints)<.8||
               Score(old,newPoints)>.45||Score(fresh,oldPoints)>.45)
                throw new InvalidOperationException("Actual old and startup file-list references are not visually discriminating.");
        }
        worker=new Thread(Collect);worker.IsBackground=true;worker.Start();
        if(!ready.Wait(3000)){stop=true;throw new InvalidOperationException("Workspace sampler did not initialize.");}
    }
    public static CloakDiagnosticPixels Start(IntPtr h,uint pid,string folder,string stage,
        string oldPath,string newPath,int l,int t,int r,int b) {
        return new CloakDiagnosticPixels(h,pid,folder,stage,oldPath,newPath,l,t,r,b);
    }
    int[] Read(Bitmap source) {
        // Read the actual raster once. Integer luminance is sufficient for
        // glyph edges; no synthesized text or OCR model assumptions.
        // Do not alpha-composite a GDI desktop capture a second time. The
        // reserved alpha bits may be unspecified; classification uses RGB.
        PixelFormat format=source.PixelFormat;
        int stride=Image.GetPixelFormatSize(format)/8;
        if(stride!=3&&stride!=4)throw new InvalidOperationException("Expected unindexed RGB workspace capture.");
        var d=source.LockBits(new Rectangle(0,0,source.Width,source.Height),ImageLockMode.ReadOnly,format);
        try{
            int[] result=new int[source.Width*source.Height];
            byte[] row=new byte[source.Width*stride];
            for(int y=0;y<source.Height;y++){
                Marshal.Copy(IntPtr.Add(d.Scan0,y*d.Stride),row,0,row.Length);
                for(int x=0;x<source.Width;x++){int p=x*stride;result[y*source.Width+x]=row[p]/4+row[p+1]/2+row[p+2]/4;}
            }
            return result;
        }finally{source.UnlockBits(d);}
    }
    List<Witness> MakePoints(int[] a,int[] b,Rectangle r) {
        var result=new List<Witness>();int w=bounds.Width;
        for(int y=r.Top;y<r.Bottom-3;y+=2)for(int x=r.Left;x<r.Right-3;x+=2){
            int p=y*w+x;
            foreach(int direction in new int[]{2,2*w}){
                int delta=a[p]-a[p+direction], opposite=b[p]-b[p+direction];
                if(Math.Abs(delta)>=65&&Math.Abs(opposite)<=18)
                    result.Add(new Witness{X=x,Y=y,NX=x+(direction==2?2:0),NY=y+(direction==2?0:2),Delta=delta});
            }
        }
        return result;
    }
    double Score(int[] pixels,List<Witness> points) {
        // C250 uses centered 95–100% scale and a fade. Search that documented
        // geometric range, tolerate subpixel projection, and never use a
        // simple darkening of the desktop as a file-name proof.
        double best=0,cx=bounds.Width*.5,cy=bounds.Height*.5;int w=bounds.Width;
        for(int i=0;i<=28;i++){
            double scale=.94+i*.0025;int matched=0;
            foreach(Witness p in points){
                int x=(int)Math.Round(cx+(p.X-cx)*scale),y=(int)Math.Round(cy+(p.Y-cy)*scale);
                int nx=(int)Math.Round(cx+(p.NX-cx)*scale),ny=(int)Math.Round(cy+(p.NY-cy)*scale);
                if(x<0||nx<0||x>=w||nx>=w||y<0||ny<0||y>=bounds.Height||ny>=bounds.Height)continue;
                int delta=pixels[y*w+x]-pixels[ny*w+nx];
                if(delta*Math.Sign(p.Delta)>=Math.Max(18,Math.Abs(p.Delta)*.2))matched++;
            }
            best=Math.Max(best,(double)matched/points.Count);
        }
        return best;
    }
    double Ms(long ticks){return 1000.0*(ticks-mark)/Stopwatch.Frequency;}
    public void MarkHidden() {
        // A genuine hide has already been verified by the native lifecycle
        // harness. Begin the sampling clock before the real launcher.
        if(Visible()) throw new InvalidOperationException("Expected visually concealed root at reveal mark.");
        mark=Stopwatch.GetTimestamp();marked=true;
    }
    void Collect(){
        try{
            SetThreadDpiAwarenessContext(new IntPtr(-4));ready.Set();
            int captured=0;bool firstSeen=false;long firstTicks=0;
            while(!stop){
                if(marked){
                    long begin=Stopwatch.GetTimestamp();bool visual=Visible();
                    var observation=new Observation{Ms=Ms(begin),Visible=visual,Evidence="hidden"};
                    Bitmap image=null;
                    if(visual){
                        if(!firstSeen){firstTicks=begin;firstSeen=true;}
                        if(Bounds(hwnd)!=bounds)throw new InvalidOperationException("Actual root/client geometry changed during workspace reopen.");
                        if(captured<64&&Ms(begin)-Ms(firstTicks)<1000){
                            image=Capture(bounds);captured++;
                            if(!Visible()||Bounds(hwnd)!=bounds){image.Dispose();image=null;observation.Evidence="transition";}
                            else observation.Evidence="pending";
                        }else observation.Evidence="outside-capture-interval";
                    }
                    observation.EndMs=Ms(Stopwatch.GetTimestamp());
                    frames.Add(new Frame{Observation=observation,Pixels=image});
                }
                Thread.Sleep(4);
            }
        }catch(Exception e){failure=e;ready.Set();}
    }
    public Result Finish(){
        stop=true;if(!worker.Join(5000))throw new InvalidOperationException("Desktop capture did not stop.");
        if(failure!=null)throw new InvalidOperationException("Workspace desktop capture failed.",failure);
        var result=new Result{OldWitnesses=oldPoints.Count,NewWitnesses=newPoints.Count,Stage=stage};
        double previous=-1,lastSample=0;
        foreach(Frame f in frames){
            Observation o=f.Observation;
            if(o.Visible&&result.FirstVisibleMs<0){result.FirstVisibleMs=o.Ms;result.PreVisibleGapMs=o.Ms-lastSample;}
            lastSample=o.Ms;
            if(f.Pixels==null)continue;
            if(previous>=0)result.MaximumVisibleGapMs=Math.Max(result.MaximumVisibleGapMs,o.Ms-previous);
            previous=o.Ms;
            int[] pixels=Read(f.Pixels);o.OldScore=Score(pixels,oldPoints);o.NewScore=Score(pixels,newPoints);
            o.Evidence="unidentified";
            int dark=0; foreach(int value in pixels) if(value<=8)dark++;
            if((double)dark/pixels.Length>=.95){o.Evidence="black";result.BlackFrames++;}
            else if(o.OldScore>=.54&&o.OldScore-o.NewScore>=.14){o.Evidence="old";result.OldFrames++;}
            else if(o.NewScore>=.54&&o.NewScore-o.OldScore>=.14){o.Evidence="new";result.NewFrames++;}
            else result.UnidentifiedFrames++;
            if(result.FirstAuthenticMs<0&&(o.Evidence=="old"||o.Evidence=="new")){
                result.FirstAuthentic=o.Evidence;result.FirstAuthenticMs=o.Ms;
            }
            result.VisibleFrames++;
            o.Frame=stage+"-"+result.VisibleFrames.ToString("D2")+".png";
            f.Pixels.Save(Path.Combine(directory,o.Frame),ImageFormat.Png);
        }
        var samples=new List<Observation>();foreach(Frame f in frames)samples.Add(f.Observation);
        result.Samples=samples.ToArray();
        return result;
    }
    public void Dispose(){
        stop=true;if(worker!=null&&worker.IsAlive)worker.Join(5000);
        foreach(Frame f in frames)if(f.Pixels!=null)f.Pixels.Dispose();
        ready.Dispose();
    }
}
'@
