param(
    [Parameter(Mandatory=$true)][string]$Candidate,
    [ValidateSet('picker','preselected','installed')][string]$Mode='picker',
    [string]$BaselineCandidate,
    [switch]$CloseTimingDiagnostic,
    [ValidateSet('Full','CloseAndTabs','ResidentOnly','ResidentStartupOnly','ConflictSetup','WorkspaceResetOnly')][string]$ProofScope='Full'
)
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'This proof is only for a disposable GitHub Actions runner.' }
Add-Type -AssemblyName System.Drawing,System.Windows.Forms,UIAutomationClient,UIAutomationTypes,WindowsBase
Add-Type @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Security.Cryptography;
using System.Runtime.InteropServices;
using System.Text;
// Read only the live descendants of the verified MTT process. Working
// set may count shared pages twice; PrivateUsage is committed private bytes.
public static class MttOwnedMetrics {
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    private struct Entry {
        public uint size, usage, pid;
        public UIntPtr heap;
        public uint module, threads, parent;
        public int priority;
        public uint flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=260)] public string name;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct Counters {
        public uint size, faults;
        public UIntPtr peakWS, ws, peakPaged, paged, peakNonPaged, nonPaged, pagefile, peakPagefile, privateUsage;
    }
    [DllImport("kernel32.dll", SetLastError=true)] private static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] private static extern bool Process32First(IntPtr h, ref Entry entry);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] private static extern bool Process32Next(IntPtr h, ref Entry entry);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll", SetLastError=true)] private static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("psapi.dll", SetLastError=true)] private static extern bool GetProcessMemoryInfo(IntPtr process, ref Counters counters, uint size);

    public sealed class Row {
        public uint Pid {get;set;}
        public string Name {get;set;}
        public long CreationUtcTicks {get;set;}
        public double CpuMilliseconds {get;set;}
        public ulong WorkingSetBytes {get;set;}
        public ulong PrivateCommitBytes {get;set;}
    }
    private static Row Metrics(Entry e) {
        IntPtr handle=OpenProcess(0x1000,false,e.pid);
        if(handle==IntPtr.Zero) return null;
        try {
            using(var proc=Process.GetProcessById((int)e.pid)) {
                var counters=new Counters();
                counters.size=(uint)Marshal.SizeOf(typeof(Counters));
                if (!GetProcessMemoryInfo(handle,ref counters,counters.size)) return null;
                return new Row {
                    Pid=e.pid, Name=e.name, CreationUtcTicks=proc.StartTime.ToUniversalTime().Ticks,
                    CpuMilliseconds=proc.TotalProcessorTime.TotalMilliseconds,
                    WorkingSetBytes=counters.ws.ToUInt64(), PrivateCommitBytes=counters.privateUsage.ToUInt64()
                };
            }
        } catch(ArgumentException) {return null;}
        catch(InvalidOperationException) {return null;}
        catch(System.ComponentModel.Win32Exception) {return null;}
        finally {CloseHandle(handle);}
    }
    public static Row[] Capture(uint root) {
        var entries=new List<Entry>();
        IntPtr h=CreateToolhelp32Snapshot(2,0);
        if(h==new IntPtr(-1)) throw new System.ComponentModel.Win32Exception();
        try {
            var e=new Entry(); e.size=(uint)Marshal.SizeOf(typeof(Entry));
            if(Process32First(h,ref e)) do {entries.Add(e);} while(Process32Next(h,ref e));
        } finally {CloseHandle(h);}
        var selected=new HashSet<uint>(); selected.Add(root);
        bool changed;
        do {
            changed=false;
            foreach (var e in entries)
                if(selected.Contains(e.parent) && selected.Add(e.pid)) changed=true;
        } while(changed);
        var output=new List<Row>();
        long rootTime=0;
        foreach(var e in entries) if(e.pid==root) {
            var row=Metrics(e); if(row==null) throw new InvalidOperationException("MTT process not measurable.");
            rootTime=row.CreationUtcTicks; output.Add(row); break;
        }
        if(rootTime==0) throw new InvalidOperationException("MTT process missing.");
        foreach(var e in entries)
            if(e.pid!=root && selected.Contains(e.pid)) {
                var row=Metrics(e);
                if(row!=null && row.CreationUtcTicks>=rootTime) output.Add(row);
            }
        return output.ToArray();
    }
}

public static class ArgusDesktopProbe {
    [StructLayout(LayoutKind.Sequential)] public struct R { public int L,T,Rt,B; }
    [StructLayout(LayoutKind.Sequential)] public struct P { public int X,Y; }
    private delegate bool WindowCallback(IntPtr hwnd, IntPtr arg);
    [DllImport("user32.dll")] static extern bool EnumWindows(WindowCallback callback, IntPtr arg);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent,WindowCallback callback,IntPtr arg);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr hwnd,StringBuilder text,int length);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd,StringBuilder text,int length);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr hwnd,int attribute,out uint value,int size);
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd,out R rect);
    [DllImport("user32.dll")] private static extern bool GetClientRect(IntPtr hwnd,out R rect);
    [DllImport("user32.dll")] private static extern bool ClientToScreen(IntPtr hwnd,ref P point);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string cls,string text);
    [DllImport("user32.dll",EntryPoint="SendMessageTimeoutW",SetLastError=true)] private static extern IntPtr SendMessageTimeout(IntPtr hwnd,uint msg,IntPtr wparam,IntPtr lparam,uint flags,uint timeout,out IntPtr result);
    [StructLayout(LayoutKind.Sequential)] private struct TrayIdentifier {
        public uint size;
        public IntPtr hwnd;
        public uint id;
        public Guid guid;
    }
    [DllImport("shell32.dll")] private static extern int Shell_NotifyIconGetRect(ref TrayIdentifier identifier,out R rect);

    [DllImport("user32.dll",CharSet=CharSet.Unicode)] private static extern IntPtr GetPropW(IntPtr hwnd,string name);
    public static bool InitialVisibilityHold(IntPtr hwnd) {
        return GetPropW(hwnd,"MTT.FileManager.ResidentInitialVisibilityHold")!=IntPtr.Zero;
    }
    public static R ClientScreenRect(IntPtr hwnd) {
        R rect;
        P origin = new P();
        if (!GetClientRect(hwnd,out rect) || !ClientToScreen(hwnd,ref origin))
            throw new InvalidOperationException("Cannot locate actual Argus client pixels.");
        return new R { L=origin.X, T=origin.Y, Rt=origin.X+rect.Rt, B=origin.Y+rect.B };
    }
    public static int NativeHitTest(IntPtr hwnd,int x,int y) {
        IntPtr result;
        int packed=(x&0xffff)|((y&0xffff)<<16);
        if(SendMessageTimeout(hwnd,0x0084,IntPtr.Zero,new IntPtr(packed),2,120,out result)==IntPtr.Zero) return Int32.MinValue;
        return result.ToInt32();
    }
    public static string WindowClass(IntPtr hwnd) {
        var text=new StringBuilder(128); GetClassName(hwnd,text,text.Capacity); return text.ToString();
    }
    [DllImport("user32.dll",EntryPoint="GetWindow")] private static extern IntPtr ConflictGetWindow(IntPtr hwnd,uint command);
    public static string NativeTitle(IntPtr hwnd) {
        var text=new StringBuilder(512); GetWindowText(hwnd,text,text.Capacity); return text.ToString();
    }
    public static IntPtr[] NativeOwnerChain(IntPtr hwnd) {
        var chain=new List<IntPtr>(); var seen=new HashSet<IntPtr>();
        IntPtr current=hwnd;
        while(current!=IntPtr.Zero && chain.Count<16 && seen.Add(current)) {
            chain.Add(current); current=ConflictGetWindow(current,4); // GW_OWNER
        }
        return chain.ToArray();
    }
    public static IntPtr[] NativeTopLevelHandles() {
        var handles=new List<IntPtr>();
        EnumWindows((hwnd,_)=> { handles.Add(hwnd); return true; },IntPtr.Zero);
        return handles.ToArray();
    }
    public static bool Responds(IntPtr hwnd) {
        IntPtr result;
        return SendMessageTimeout(hwnd,0,IntPtr.Zero,IntPtr.Zero,2,120,out result)!=IntPtr.Zero;
    }
    [DllImport("user32.dll",EntryPoint="PostMessageW",SetLastError=true)] private static extern bool PostMessage(IntPtr hwnd,uint msg,IntPtr wparam,IntPtr lparam);
    public static long PostNativeClose(IntPtr hwnd,uint expectedPid) {
        if(Pid(hwnd)!=expectedPid || !IsWindowVisible(hwnd)) throw new InvalidOperationException("Native close must target the verified visible app.");
        long tick=Stopwatch.GetTimestamp();
        if(!PostMessage(hwnd,0x0112,new IntPtr(0xF060),IntPtr.Zero)) throw new System.ComponentModel.Win32Exception();
        return tick;
    }
    public class CloseSample {
        public long StartTicks {get;set;}
        public bool RootRawVisible {get;set;}
        public bool RootVisual {get;set;}
        public long RootTicks {get;set;}
        public bool ChildRawVisible {get;set;}
        public bool ChildVisual {get;set;}
        public long ChildTicks {get;set;}
        public string[] RootTop {get;set;}
        public string[] RootUserTop {get;set;}
        public string[] ChildTop {get;set;}
        public long TopTicks {get;set;}
        public bool ProcessExited {get;set;}
        public long ExitTicks {get;set;}
    }
    public class CloseSampler : IDisposable {
        readonly IntPtr root,child;
        readonly uint rootPid,childPid;
        readonly Process process;
        readonly System.Threading.Thread worker;
        readonly System.Threading.ManualResetEventSlim ready=new System.Threading.ManualResetEventSlim(false);
        readonly List<CloseSample> samples=new List<CloseSample>();
        volatile bool stop;
        Exception failure;
        public CloseSampler(IntPtr root,IntPtr child,uint rootPid,uint childPid) {
            if(Pid(root)!=rootPid || Pid(child)!=childPid || GetAncestor(child,2)!=root)
                throw new InvalidOperationException("Close sampler may only observe the exact owned root and embedded child.");
            this.root=root; this.child=child; this.rootPid=rootPid; this.childPid=childPid;
            process=Process.GetProcessById((int)rootPid);
            worker=new System.Threading.Thread(Collect); worker.IsBackground=true; worker.Start();
            if(!ready.Wait(2000)) { stop=true; throw new InvalidOperationException("Native visibility observer did not initialize."); }
            if(failure!=null) throw new InvalidOperationException("Visibility observation failed",failure);
        }
        static bool Visual(IntPtr win,uint expectedPid,out bool raw) {
            raw=Pid(win)==expectedPid && IsWindowVisible(win);
            if(!raw) return false;
            uint cloak;
            return !(DwmGetWindowAttribute(win,14,out cloak,4)==0 && cloak!=0);
        }
        void Collect() {
            try {
                // Separate the precise native visibility samples from the more
                // expensive PowerShell process enumeration and DWM queries.
                while(!stop) {
                    var r=new CloseSample {StartTicks=Stopwatch.GetTimestamp()}; bool raw;
                    r.RootVisual=Visual(root,rootPid,out raw); r.RootRawVisible=raw; r.RootTicks=Stopwatch.GetTimestamp();
                    r.ChildVisual=Visual(child,childPid,out raw); r.ChildRawVisible=raw; r.ChildTicks=Stopwatch.GetTimestamp();
                    var a=new List<string>(); var b=new List<string>(); var user=new List<string>();
                    EnumWindows((hwnd,_)=> {
                        uint owner=Pid(hwnd); bool v;
                        if((owner==rootPid || owner==childPid) && Visual(hwnd,owner,out v)) {
                            var cls=new StringBuilder(128); GetClassName(hwnd,cls,128);
                            string item=cls.ToString()+"@0x"+hwnd.ToInt64().ToString("X");
                            (owner==rootPid?a:b).Add(item);
                            if(owner==rootPid && !IsVerifiedNonVisualWinitHelper(hwnd,rootPid)) user.Add(item);
                        }
                        return true;
                    },IntPtr.Zero);
                    r.RootTop=a.ToArray(); r.RootUserTop=user.ToArray(); r.ChildTop=b.ToArray(); r.TopTicks=Stopwatch.GetTimestamp();
                    r.ProcessExited=process.HasExited; r.ExitTicks=Stopwatch.GetTimestamp();
                    lock(samples) samples.Add(r); ready.Set();
                    System.Threading.Thread.Sleep(10);
                }
            } catch(Exception e) { failure=e; ready.Set(); }
        }
        public CloseSample[] Finish() {
            stop=true;
            if(!worker.Join(2000)) throw new InvalidOperationException("Visibility observation thread did not finish.");
            if(failure!=null) throw new InvalidOperationException("Visibility observation failed",failure);
            lock(samples) return samples.ToArray();
        }
        public void Dispose() { stop=true; if(worker.Join(2000)) { ready.Dispose(); process.Dispose(); } }
    }
    public static void ClickMainClose(IntPtr hwnd) { ClickMainClose(hwnd,false); }
    public static P MainClosePoint(IntPtr hwnd) {
        R client; P origin=new P();
        if(!GetClientRect(hwnd,out client) || !ClientToScreen(hwnd,ref origin))
            throw new InvalidOperationException("No MTT client rectangle.");
        double scale=GetDpiForWindow(hwnd)/96.0;
        return new P { X=origin.X+client.Rt-(int)Math.Round(23*scale), Y=origin.Y+(int)Math.Round(18*scale) };
    }
    public static long ClickMainClose(IntPtr hwnd,bool fast) {
        P point=MainClosePoint(hwnd);
        int x=point.X, y=point.Y;
        IntPtr target=At(x,y);
        if(GetAncestor(target,2)!=hwnd || Pid(target)!=Pid(hwnd))
            throw new InvalidOperationException("Refusing to click a close button outside the verified MTT root.");
        if(!fast) { Click(x,y); return 0; }
        // A real early click still settles the cursor and holds the mouse
        // long enough for the UI frame to observe it. Report the real release.
        // WindowFromPoint alone can return a HWND for coordinates outside
        // the physical desktop. SetCursorPos clamps there. Verify actual
        // cursor placement and actual hit before sending the physical X.
        if(!SetCursorPos(x,y)) throw new InvalidOperationException("Could not position physical cursor on X.");
        System.Threading.Thread.Sleep(100);
        P actual;
        if(!GetCursorPos(out actual) || actual.X!=x || actual.Y!=y ||
           GetAncestor(At(actual.X,actual.Y),2)!=hwnd || Pid(At(actual.X,actual.Y))!=Pid(hwnd))
            throw new InvalidOperationException("Physical X cursor clamped or hit changed: requested "+x+","+y+"; actual "+actual.X+","+actual.Y);
        Console.WriteLine("Verified physical X cursor at "+actual.X+","+actual.Y+" on exact HWND "+hwnd.ToInt64());
        mouse_event(2,0,0,0,UIntPtr.Zero);
        System.Threading.Thread.Sleep(100);
        long release=Stopwatch.GetTimestamp();
        mouse_event(4,0,0,0,UIntPtr.Zero);
        return release;
    }
    // The exact Argus v0.10.1 tray identity format is pinned by its upstream
    // tray_identity.rs golden test. GUID lookup is independent of tooltip and
    // distinguishes separate Argus processes in the same Windows notification area.
    public static Guid ArgusGuid(string identifier,string executable) {
        var path=executable.Replace('/','\\');
        var normalized=new StringBuilder();
        foreach(char c in path) normalized.Append(c>='A' && c<='Z' ? (char)(c+32) : c);
        path=normalized.ToString();
        if(path.StartsWith(@"\\?\unc\",StringComparison.Ordinal)) path=@"\\"+path.Substring(8);
        else if(path.StartsWith(@"\\?\",StringComparison.Ordinal)) path=path.Substring(4);
        var prefix=Encoding.UTF8.GetBytes("argus.tray-icon.v1\0"+identifier+"\0");
        var suffix=Encoding.Unicode.GetBytes(path);
        byte[] bytes=new byte[prefix.Length+suffix.Length];
        Buffer.BlockCopy(prefix,0,bytes,0,prefix.Length);
        Buffer.BlockCopy(suffix,0,bytes,prefix.Length,suffix.Length);
        byte[] hash;
        using(var sha=SHA256.Create()) hash=sha.ComputeHash(bytes);
        hash[6]=(byte)((hash[6]&15)|128);
        hash[8]=(byte)((hash[8]&63)|128);
        return Guid.ParseExact(BitConverter.ToString(hash,0,16).Replace("-",""),"N");
    }
    public static int TrayResult(Guid guid) {
        var identity=new TrayIdentifier {size=(uint)Marshal.SizeOf(typeof(TrayIdentifier)),guid=guid};
        R rect;
        return Shell_NotifyIconGetRect(ref identity,out rect);
    }
    public static R TrayRect(Guid guid) {
        var identity=new TrayIdentifier {size=(uint)Marshal.SizeOf(typeof(TrayIdentifier)),guid=guid};
        R rect;
        if(Shell_NotifyIconGetRect(ref identity,out rect)!=0)
            throw new InvalidOperationException("Exact tray GUID has no rectangle.");
        return rect;
    }

    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr hwnd,uint flags);
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hwnd,int show);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hwnd,IntPtr after,int x,int y,int w,int h,uint flags);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(P p);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out P point);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags,uint dx,uint dy,int data,UIntPtr extra);
    public static IntPtr At(int x,int y) { return WindowFromPoint(new P { X=x,Y=y }); }
    public static void Click(int x,int y) {
        Click(x,y,150,110,300);
    }
    public static void Click(int x,int y,int before,int down,int after) {
        SetCursorPos(x,y); System.Threading.Thread.Sleep(before);
        mouse_event(2,0,0,0,UIntPtr.Zero); System.Threading.Thread.Sleep(down);
        mouse_event(4,0,0,0,UIntPtr.Zero); System.Threading.Thread.Sleep(after);
    }
    // Match the previously proven desktop input cadence. Egui needs time
    // to observe the moved pointer and hit target before the button down.
    // Measure from real mouse release, not the hover/hold setup time.
    public static long ClickWithReleaseTimestamp(int x,int y) {
        SetCursorPos(x,y);
        System.Threading.Thread.Sleep(150);
        mouse_event(2,0,0,0,UIntPtr.Zero);
        System.Threading.Thread.Sleep(110);
        long released=Stopwatch.GetTimestamp();
        mouse_event(4,0,0,0,UIntPtr.Zero);
        return released;
    }
    [DllImport("user32.dll")] private static extern void keybd_event(byte vk,byte scan,uint flags,UIntPtr extra);
    public static void HeldCtrlPaste() {
        keybd_event(0x11,0,0,UIntPtr.Zero);
        try {
            System.Threading.Thread.Sleep(60);
            keybd_event(0x56,0,0,UIntPtr.Zero);
            try { System.Threading.Thread.Sleep(220); }
            finally { keybd_event(0x56,0,2,UIntPtr.Zero); }
        } finally { keybd_event(0x11,0,2,UIntPtr.Zero); }
    }
    public static void Drag(int x,int y,int end) {
        SetCursorPos(x,y);
        mouse_event(2,0,0,0,UIntPtr.Zero);
        for(var i=1;i<=12;i++) {
            SetCursorPos(x+(end-x)*i/12,y);
            System.Threading.Thread.Sleep(30);
        }
        mouse_event(4,0,0,0,UIntPtr.Zero);
    }
    private static bool IsArgus(IntPtr hwnd) {
        var name=new StringBuilder(128);
        GetClassName(hwnd,name,name.Capacity);
        if(name.ToString()!="Zed::Window") return false;
        var title=new StringBuilder(128);
        return GetWindowText(hwnd,title,title.Capacity)>0;
    }
    public static IntPtr EmbeddedArgus(IntPtr parent) {
        var found=IntPtr.Zero;
        EnumChildWindows(parent,(hwnd,_) => {
            if (!IsArgus(hwnd)) return true;
            found=hwnd; return false;
        },IntPtr.Zero);
        return found;
    }
    public static IntPtr VisibleStandaloneArgus(uint target) {
        var found=IntPtr.Zero;
        EnumWindows((hwnd,_) => {
            if (Pid(hwnd)!=target || !IsWindowVisible(hwnd) || !IsArgus(hwnd)) return true;
            found=hwnd; return false;
        },IntPtr.Zero);
        return found;
    }
    [DllImport("user32.dll",EntryPoint="GetWindowLongPtrW",SetLastError=true)] private static extern IntPtr GetWindowLongPtr(IntPtr hwnd,int index);
    [DllImport("user32.dll",SetLastError=true)] private static extern bool GetLayeredWindowAttributes(IntPtr hwnd,out uint key,out byte alpha,out uint flags);
    private static readonly HashSet<string> ReportedWinitHelpers=new HashSet<string>();
    private static bool IsVerifiedNonVisualWinitHelper(IntPtr hwnd,uint target) {
        // Exact vendored Winit create_event_target_window creates an initially
        // zero-size LAYERED|TOOLWINDOW|NOACTIVATE|TRANSPARENT message target
        // and explicitly sets WS_VISIBLE solely for WM_PAINT. Windows may
        // enlarge the native rectangle to 16x16. Its callback never supplies
        // a layered surface or alpha attributes; the renderer cannot display
        // such an uninitialized layered HWND (Microsoft Window Features).
        // Refuse unfamiliar classes/PIDs/titles, dimensions, styles or any
        // observed nonzero initialized alpha. Keep every actual user window.
        var cls=new StringBuilder(128);
        if(Pid(hwnd)!=target || GetClassName(hwnd,cls,cls.Capacity)<=0 || cls.ToString()!="Winit Thread Event Target") return false;
        R rect;
        if(!GetWindowRect(hwnd,out rect)) return false;
        long exStyle=GetWindowLongPtr(hwnd,-20).ToInt64();
        long style=GetWindowLongPtr(hwnd,-16).ToInt64();
        long expectedEx=0x080800A0L; // noactivate|layered|toolwindow|transparent
        long expectedStyle=0x90000000L; // popup|visible
        var title=new StringBuilder(128); GetWindowText(hwnd,title,title.Capacity);
        uint color,flags; byte alpha;
        bool initialized=GetLayeredWindowAttributes(hwnd,out color,out alpha,out flags);
        int error=initialized?0:Marshal.GetLastWin32Error();
        int bound=(int)Math.Ceiling(16.0*Math.Max(96u,GetDpiForWindow(hwnd))/96.0);
        int width=rect.Rt-rect.L,height=rect.B-rect.T;
        bool tiny=width>=0 && width<=bound && height>=0 && height<=bound && Math.Abs(rect.L)<=bound && Math.Abs(rect.T)<=bound;
        bool transparent=!initialized || ((flags&2u)!=0 && alpha==0);
        bool safe=title.Length==0 && tiny && (exStyle&expectedEx)==expectedEx && (style&expectedStyle)==expectedStyle && transparent;
        string key=target+":"+hwnd.ToInt64();
        lock(ReportedWinitHelpers) if(ReportedWinitHelpers.Add(key)) Console.WriteLine(
            "Observed exact Winit event target PID {0} HWND 0x{1:X}, rect {2},{3},{4},{5} ({6}x{7}), style 0x{8:X}, exstyle 0x{9:X}, titleLen {10}, layered attributes initialized={11}, alpha={12}, flags=0x{13:X}, lastError={14}, excluded as verified nonvisual={15}",
            target,hwnd.ToInt64(),rect.L,rect.T,rect.Rt,rect.B,width,height,style,exStyle,title.Length,initialized,alpha,flags,error,safe);
        return safe;
    }
    public static R VerifiedWinitHelperRect(uint target) {
        R result=new R();
        EnumWindows((hwnd,_)=> {
            if(Pid(hwnd)==target && IsWindowVisible(hwnd) && IsVerifiedNonVisualWinitHelper(hwnd,target)) {
                R rect; if(GetWindowRect(hwnd,out rect)) {result=rect;return false;}
            }
            return true;
        },IntPtr.Zero);
        return result;
    }
    private static int UserTopLevelCount(uint target,bool excludeVerifiedWinitHelper) {
        int count=0;
        EnumWindows((hwnd,_) => {
            uint cloak;
            if(Pid(hwnd)==target && IsWindowVisible(hwnd) &&
                !(DwmGetWindowAttribute(hwnd,14,out cloak,4)==0 && cloak!=0) &&
                !(excludeVerifiedWinitHelper && IsVerifiedNonVisualWinitHelper(hwnd,target))) count++;
            return true;
        },IntPtr.Zero);
        return count;
    }
    public static int VisibleTopLevelCount(uint target) { return UserTopLevelCount(target,false); }
    public static int VisibleMttUserTopLevelCount(uint target) { return UserTopLevelCount(target,true); }
    public static uint Pid(IntPtr hwnd) { uint id; GetWindowThreadProcessId(hwnd,out id); return id; }
    public static IntPtr FindPicker(uint wanted) {
        IntPtr found=IntPtr.Zero;
        EnumWindows((hwnd,_) => {
            if(Pid(hwnd)!=wanted || !IsWindowVisible(hwnd)) return true;
            var type=new StringBuilder(128); GetClassName(hwnd,type,type.Capacity);
            if(type.ToString()!="#32770") return true;
            found=hwnd; return false;
        },IntPtr.Zero);
        return found;
    }
    public static IntPtr FindMttAny(uint wanted) {
        IntPtr found=IntPtr.Zero;
        EnumWindows((hwnd,_) => {
            var title=new StringBuilder(256); GetWindowText(hwnd,title,title.Capacity);
            if(Pid(hwnd)!=wanted || !(title.ToString().Contains("BD Explorer") || title.ToString().Contains("MTT File Manager"))) return true;
            found=hwnd; return false;
        },IntPtr.Zero);
        return found;
    }
    public static IntPtr FindMtt(uint wanted) {
        IntPtr found=IntPtr.Zero;
        EnumWindows((hwnd,_) => {
            uint cloak;
            var title=new StringBuilder(256);
            GetWindowText(hwnd,title,title.Capacity);
            if(Pid(hwnd)!=wanted || !IsWindowVisible(hwnd) || !(title.ToString().Contains("BD Explorer") || title.ToString().Contains("MTT File Manager"))
                || (DwmGetWindowAttribute(hwnd,14,out cloak,4)==0 && cloak!=0)) return true;
            found=hwnd; return false;
        },IntPtr.Zero);
        return found;
    }
}
'@
$null=[ArgusDesktopProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
if ($Mode -eq 'installed') {
    $winitBlob=(& git.exe -C (Join-Path $PSScriptRoot '../..') rev-parse 'HEAD:vendor/winit/src/platform_impl/windows/event_loop.rs') -join ''
    if ($LASTEXITCODE -or $winitBlob -cne 'dd403c63b5cf369e3d9ea8b76681ebd5bd849ca0') { throw 'Unexpected vendored Winit event-target source; refusing helper classification.' }
    Write-Host "Verified exact vendored Winit event-target source blob $winitBlob"
}
$fixture=New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'mtt-argus-actual-fixture') -Force
$shots=New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'mtt-argus-actual-shots') -Force
Set-Content -LiteralPath (Join-Path $fixture 'synthetic.txt') -Value 'MTT Argus candidate test'
if ($Mode -eq 'installed') {
    $argus=Join-Path (Split-Path -Parent $Candidate) 'argus/Argus.exe'
} else {
    $argus=Join-Path $fixture 'Argus_0.10.1_x64.exe'
    Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/Ray-lea/Argus/releases/download/v0.10.1/Argus_0.10.1_x64.exe' -OutFile $argus
}
$expectedArgusDigest = if ($Mode -eq 'installed') {
    . (Join-Path $PSScriptRoot '../../installer/verify-argus-staging.ps1')
    $null = Get-VerifiedArgusBundle (Split-Path -Parent $argus)
    $env:BD_EXPLORER_EMBEDDED_ARGUS_SHA256
} else { '812d1f60254ccd0c14a24a18b55605aa0f109dde2b6a08b99feb15e0d8238a54' }
if ((Get-FileHash $argus -Algorithm SHA256).Hash -ne $expectedArgusDigest) {
    throw 'Unexpected Argus digest'
}
$env:MTT_ARGUS_TEST_MODE=$Mode
$env:MTT_ARGUS_TEST_SOURCE=$argus
$env:MTT_ARGUS_TEST_STATE=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager\state\app_state.db'
if ($Mode -ne 'installed' -and (Test-Path $env:MTT_ARGUS_TEST_STATE)) { throw 'Expected disposable unseeded MTT profile' }
@'
import os, sqlite3
from pathlib import Path
p=Path(os.environ["MTT_ARGUS_TEST_STATE"])
p.parent.mkdir(parents=True, exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute("CREATE TABLE IF NOT EXISTS user_preferences (key TEXT PRIMARY KEY, value TEXT)")
    db.executemany("INSERT OR REPLACE INTO user_preferences VALUES (?,?)",[
        ("language","en"),("theme_mode","dark"),("interface_scale","1"),("dual_panel_enabled","false"),
        ("view_mode","list"),("show_preview_panel","false"),("new_tab_location","current"),
        ("minimize_to_tray","false"),("window_is_maximized","false"),("window_width","900"),("window_height","660")])
    if os.environ["MTT_ARGUS_TEST_MODE"]=="preselected":
        db.execute("INSERT INTO user_preferences VALUES (?,?)",("argus_portable_executable",os.environ["MTT_ARGUS_TEST_SOURCE"]))
    if os.environ["MTT_ARGUS_TEST_MODE"]=="installed":
        db.execute("DELETE FROM user_preferences WHERE key='argus_portable_executable'")
'@ | python -
if ($LASTEXITCODE) { throw 'Fixture preferences failed' }

$telemetryPath=Join-Path $shots 'argus-resource-comparison.json'
$telemetry=[ordered]@{
    os=(Get-CimInstance Win32_OperatingSystem).Caption
    logicalProcessors=[Environment]::ProcessorCount
    binarySha256=(Get-FileHash -LiteralPath $Candidate -Algorithm SHA256).Hash
    note='Same runner, exact executable, same fixture and starting preferences. Ordered fresh process launches, not cold OS boots. Working set sums can include shared resident pages twice. Private commit uses PROCESS_MEMORY_COUNTERS_EX.PrivateUsage. CPU is percent of one logical core and uses only stable live identities observed at both endpoints. Processes born and exited between endpoints are not counted.'
    timings_ms=[ordered]@{}
    phases=@()
    tray_proof=@()
    close_proof=@()
    argus_only_proof=@()
    file_operation_close_proof=@()
    resident_proof=@()
    workspace_reset_proof=@()
    embedded_chrome_proof=@()
    embedded_search_proof=@()
    embedded_navigation_proof=@()
    portable_notice_proof=@()
}
function Write-Telemetry {
    $telemetry | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $telemetryPath -Encoding UTF8
}
# A failed lookup is paired with a positive control below. Never click or
# remove an icon to force an absence, and never identify an icon by name alone.
if ([ArgusDesktopProbe]::ArgusGuid('dev.argus.taskmanager','C:\Program Files\Argus\argus.exe') -ne [Guid]'0caa9b7e-74ed-8890-a7b4-8161052a40f6') {
    throw 'Pinned Argus tray-GUID test vector mismatch.'
}
function Get-OwnedArgusGuid([uint32]$PidToInspect) {
    $process=Get-CimInstance Win32_Process -Filter "ProcessId=$PidToInspect"
    $id=[regex]::Match($process.CommandLine,'--identifier\s+"?(dev\.argus\.taskmanager\.mtt\.[0-9a-fA-F]{32})')
    if (-not $id.Success -or -not $process.ExecutablePath) { throw 'Cannot identify exact owned Argus tray GUID.' }
    [ArgusDesktopProbe]::ArgusGuid($id.Groups[1].Value,$process.ExecutablePath)
}
function Assert-NoOwnedTray([string]$Stage,[Guid]$Owned) {
    if ([ArgusDesktopProbe]::FindWindow('Shell_TrayWnd',$null) -eq [IntPtr]::Zero) {
        throw 'No active Windows notification area for the Argus tray check.'
    }
    $result=[ArgusDesktopProbe]::TrayResult($Owned)
    $telemetry.tray_proof+= [ordered]@{ stage=$Stage; guid=$Owned.ToString(); lookupHresult=$result; absent=($result -ne 0) }
    Write-Telemetry
    if ($result -eq 0) { throw "Owned Argus icon registered in notification area (including overflow): $Stage" }
    Write-Host "Owned Argus tray GUID not located at $Stage (HRESULT $result)."
}
function Start-ExternalArgusFixture {
    $identifier='dev.argus.taskmanager.mtt.external.'+[Guid]::NewGuid().ToString('N')
    $oldRoaming=$env:APPDATA; $oldLocal=$env:LOCALAPPDATA
    try {
        $env:APPDATA=Join-Path $fixture.FullName 'external-roaming'
        $env:LOCALAPPDATA=Join-Path $fixture.FullName 'external-local'
        $profile=(New-Item -ItemType Directory -Path (Join-Path $env:APPDATA $identifier) -Force).FullName
        $null=New-Item -ItemType Directory -Path $env:LOCALAPPDATA -Force
        Set-Content -LiteralPath (Join-Path $profile 'settings.json') -Encoding Ascii -Value '{"onboarding":999,"seenVersion":"0.10.1","closeToTray":false,"trayVisible":true,"hotkeyEnabled":false,"updateCheck":false,"updateNotify":false}'
        $exactArgusPath=(Resolve-Path -LiteralPath $argus).Path
        $p=Start-Process -FilePath $exactArgusPath -ArgumentList @('--identifier',$identifier,'--opaque-window') -WorkingDirectory (Split-Path $argus) -PassThru
        return [pscustomobject]@{
            Process=$p
            Guid=[ArgusDesktopProbe]::ArgusGuid($identifier,$exactArgusPath)
        }
    } finally {
        $env:APPDATA=$oldRoaming; $env:LOCALAPPDATA=$oldLocal
    }
}
function Find-TrayOverflowButton {
    $handle=[ArgusDesktopProbe]::FindWindow('Shell_TrayWnd',$null)
    if ($handle -eq [IntPtr]::Zero) { return }
    $taskbar=[Windows.Automation.AutomationElement]::FromHandle($handle)
    $buttons=$taskbar.FindAll([Windows.Automation.TreeScope]::Descendants,
        [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::Button))
    foreach ($b in $buttons) {
        if ($b.Current.Name -match 'show hidden icons|notification area overflow|system tray overflow' -or
            $b.Current.AutomationId -eq 'SystemTrayOverflowButton') { return $b }
    }
}
function Find-VisibleTrayOverflow {
    foreach ($class in @('TopLevelWindowForOverflowXamlIsland','NotifyIconOverflowWindow')) {
        $window=[ArgusDesktopProbe]::FindWindow($class,$null)
        if ($window -ne [IntPtr]::Zero -and [ArgusDesktopProbe]::IsWindowVisible($window)) {
            return $window
        }
    }
}
function Verify-TrayWithControl([string]$Stage,[Guid]$Owned,[Guid]$Control) {
    # GUID lookup addresses the registered icon rather than visibility of its
    # pin. Also open and observe the notification overflow when available.
    $overflow=Find-TrayOverflowButton
    $invoked=$false
    $expanded=$false
    try {
        if ($overflow) {
            try {
                $pattern=$overflow.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern)
                $pattern.Invoke()
                $invoked=$true
                $null=Wait-Until { Find-VisibleTrayOverflow } 'visible notification overflow window' 3
                $expanded=$true
            } catch {
                Write-Warning "Notification overflow visibility not independently confirmed: $($_.Exception.Message)"
            }
        }
        $null=Wait-Until { [ArgusDesktopProbe]::TrayResult($Control) -eq 0 } 'independent Argus tray positive control' 8
        Assert-NoOwnedTray $Stage $Owned
        $last=$telemetry.tray_proof[-1]
        $last['independentPositiveControl']=$true
        $last['overflowInvokeCompleted']=$invoked
        $last['overflowVisibleConfirmed']=$expanded
        Write-Telemetry
        Write-Host "Independent Argus tray positive control verified; overflow visible independently confirmed: $expanded."
    } finally {
        if ($invoked) {
            try { (Find-TrayOverflowButton).GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke() } catch {}
        }
    }
}

function Measure-OwnedIdle([string]$Phase,[int]$Root,[uint32]$Argus=0) {
    $first=@([MttOwnedMetrics]::Capture([uint32]$Root))
    $watch=[Diagnostics.Stopwatch]::StartNew()
    Start-Sleep -Milliseconds 2000
    $second=@([MttOwnedMetrics]::Capture([uint32]$Root))
    $duration=$watch.Elapsed.TotalMilliseconds
    $old=@{}
    foreach ($row in $first) { $old["$($row.Pid):$($row.CreationUtcTicks)"]=$row }
    $current=@()
    foreach($row in $second) {
        $key="$($row.Pid):$($row.CreationUtcTicks)"
        $previous=$old[$key]
        $cpu=$null
        if ($previous) { $cpu=[Math]::Max(0,($row.CpuMilliseconds-$previous.CpuMilliseconds)*100/$duration) }
        $current+= [ordered]@{
            name=$row.Name; pid=$row.Pid; creationUtcTicks=$row.CreationUtcTicks
            workingSetMiB=[Math]::Round($row.WorkingSetBytes/1MB,3)
            privateCommitMiB=[Math]::Round($row.PrivateCommitBytes/1MB,3)
            cpuOneCorePercent=if($null -eq $cpu){$null}else{[Math]::Round($cpu,3)}
        }
    }
    $endKeys=@($second | ForEach-Object { "$($_.Pid):$($_.CreationUtcTicks)" })
    $lost=@($first | Where-Object { "$($_.Pid):$($_.CreationUtcTicks)" -notin $endKeys })
    $new=@($current | Where-Object { $null -eq $_.cpuOneCorePercent })
    $mt=@($current | Where-Object { $_.pid -eq $Root })
    $ar=@($current | Where-Object { $_.pid -eq $Argus })
    if ($mt.Count -ne 1 -or ($Argus -ne 0 -and $ar.Count -ne 1)) { throw "$Phase did not measure its owned application process(es)." }
    if ($Argus -eq 0 -and @($current | Where-Object { $_.name -eq 'argus.exe' }).Count) { throw 'MTT-only baseline unexpectedly ran Argus.' }
    $sum=[ordered]@{
        workingSetMiB=[Math]::Round(($current | ForEach-Object { $_.workingSetMiB } | Measure-Object -Sum).Sum,3)
        privateCommitMiB=[Math]::Round(($current | ForEach-Object { $_.privateCommitMiB } | Measure-Object -Sum).Sum,3)
        cpuOneCorePercent=[Math]::Round(($current | ForEach-Object { $_.cpuOneCorePercent } | Measure-Object -Sum).Sum,3)
    }
    $phaseResult=[ordered]@{
        phase=$Phase; window_ms=[Math]::Round($duration,1); processCount=$current.Count
        cpuCompleteForObservedProcesses=($lost.Count -eq 0 -and $new.Count -eq 0)
        departedObserved=$lost.Count; newlyObserved=$new.Count
        mtt=$mt[0]; argus=if($ar.Count -eq 1){$ar[0]}else{$null}; treeTotal=$sum; processes=$current
    }
    $telemetry.phases+= $phaseResult
    Write-Telemetry
    Write-Host ("{0}: tree {1:N2} MiB WS / {2:N2} MiB private commit, {3:N2}% one CPU core, {4} processes over {5:N0} ms; CPU stable identities: {6}" -f $Phase,$sum.workingSetMiB,$sum.privateCommitMiB,$sum.cpuOneCorePercent,$current.Count,$duration,$phaseResult.cpuCompleteForObservedProcesses)
    Write-Host ($phaseResult | ConvertTo-Json -Depth 8 -Compress)
}
function Wait-Until([scriptblock]$Condition,[string]$Stage,[int]$Seconds=15) {
    $sw=[Diagnostics.Stopwatch]::StartNew()
    do {
        $value=& $Condition
        if ($value -and ($value -isnot [IntPtr] -or $value -ne [IntPtr]::Zero)) { return $value }
        Start-Sleep -Milliseconds 150
    } while ($sw.Elapsed.TotalSeconds -lt $Seconds)
    throw "Timed out: $Stage"
}
function Rect([IntPtr]$Window) {
    $r=New-Object ArgusDesktopProbe+R
    if (-not [ArgusDesktopProbe]::GetWindowRect($Window,[ref]$r)) { throw 'No target window rectangle' }
    return $r
}
function Capture([string]$Name) {
    if ([ArgusDesktopProbe]::GetAncestor([ArgusDesktopProbe]::GetForegroundWindow(),2) -ne $hwnd) {
        throw "MTT is not foreground for capture $Name"
    }
    $r=Rect $hwnd
    $screen=[Windows.Forms.Screen]::PrimaryScreen.Bounds
    $left=[Math]::Max(0,$r.L); $top=[Math]::Max(0,$r.T)
    $w=[Math]::Min($screen.Width,$r.Rt)-$left; $h=[Math]::Min($screen.Height,$r.B)-$top
    $b=[Drawing.Bitmap]::new([int]$w,[int]$h)
    try {
        $g=[Drawing.Graphics]::FromImage($b)
        try { $g.CopyFromScreen($left,$top,0,0,$b.Size) } finally { $g.Dispose() }
        $b.Save((Join-Path $shots "$Name.png"),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $b.Dispose() }
}
# The original standalone build paints the brand and 4 caption buttons in
# this same 48-DIP client row. Positive-control those actual pixels before
# requiring the installed embedded child to have empty side regions.
function Count-TitleInk([Drawing.Bitmap]$Bitmap,[int]$Left,[int]$Top,[int]$Right,[int]$Bottom) {
    $hist=@{}
    for ($y=$Top;$y -lt $Bottom;$y++) {
        for ($x=$Left;$x -lt $Right;$x++) {
            $key=$Bitmap.GetPixel($x,$y).ToArgb()
            $hist[$key]=1+[int]$hist[$key]
        }
    }
    $mode=$hist.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1
    $background=[Drawing.Color]::FromArgb([int]$mode.Key)
    $ink=0
    for ($y=$Top;$y -lt $Bottom;$y++) {
        for ($x=$Left;$x -lt $Right;$x++) {
            $p=$Bitmap.GetPixel($x,$y)
            if (([Math]::Abs([int]$p.R-$background.R)+[Math]::Abs([int]$p.G-$background.G)+[Math]::Abs([int]$p.B-$background.B)) -gt 45) { $ink++ }
        }
    }
    return $ink
}
function Capture-ArgusChrome([IntPtr]$Window,[string]$Stage,[bool]$Embedded) {
    $pidValue=[ArgusDesktopProbe]::Pid($Window)
    if (-not $pidValue -or (Get-Process -Id $pidValue).ProcessName -ne 'argus' -or -not [ArgusDesktopProbe]::IsWindowVisible($Window)) {
        throw 'Argus chrome proof must inspect the exact visible Argus HWND.'
    }
    $r=[ArgusDesktopProbe]::ClientScreenRect($Window)
    $scale=[ArgusDesktopProbe]::GetDpiForWindow($Window)/96.0
    $width=$r.Rt-$r.L
    $height=[int](48*$scale)
    $screen=[Windows.Forms.Screen]::FromHandle($Window).Bounds
    if ($width -lt 600*$scale -or $r.L -lt $screen.Left -or $r.Rt -gt $screen.Right -or $r.T -lt $screen.Top -or $r.T+$height -gt $screen.Bottom) {
        throw "Argus client title row $Stage is not fully visible: $width x $height."
    }
    $centerX=$r.L+[int]($width/2)
    $centerY=$r.T+[int](24*$scale)
    if ([ArgusDesktopProbe]::Pid([ArgusDesktopProbe]::At($centerX,$centerY)) -ne $pidValue) {
        throw 'Another window covers the Argus title row.'
    }
    $bmp=[Drawing.Bitmap]::new($width,$height)
    try {
        $g=[Drawing.Graphics]::FromImage($bmp)
        try { $g.CopyFromScreen($r.L,$r.T,0,0,$bmp.Size) } finally { $g.Dispose() }
        $bmp.Save((Join-Path $shots "$Stage-actual-title-row.png"),[Drawing.Imaging.ImageFormat]::Png)
        $left=Count-TitleInk $bmp ([int](8*$scale)) ([int](8*$scale)) ([int](112*$scale)) ([int](39*$scale))
        $right=Count-TitleInk $bmp ($width-[int](184*$scale)) ([int](4*$scale)) ($width-[int](8*$scale)) ([int](33*$scale))
        $center=Count-TitleInk $bmp ([int]($width*.35)) ([int](8*$scale)) ([int]($width*.65)) ([int](40*$scale))
    } finally { $bmp.Dispose() }
    $hits=@()
    foreach($offset in @(23,69,115,161)) {
        $hx=$r.Rt-[int]($offset*$scale);$hy=$r.T+[int](16*$scale)
        if ([ArgusDesktopProbe]::Pid([ArgusDesktopProbe]::At($hx,$hy)) -ne $pidValue) { throw 'Another window covers the Argus caption proof point.' }
        $hit=[ArgusDesktopProbe]::NativeHitTest($Window,$hx,$hy)
        if ($hit -eq [int]::MinValue) { throw 'Native caption probe did not respond.' }
        $hits+=$hit
    }
    if ([ArgusDesktopProbe]::Pid([ArgusDesktopProbe]::At($r.L+[int](34*$scale),$r.T+[int](24*$scale))) -ne $pidValue) {
        throw 'Another window covers the Argus brand proof point.'
    }
    $entry=[ordered]@{stage=$Stage;pid=$pidValue;embedded=$Embedded;client_width=$width;dpi=[ArgusDesktopProbe]::GetDpiForWindow($Window);left_ink=$left;right_ink=$right;search_ink=$center;former_caption_hit_tests=$hits}
    $telemetry.embedded_chrome_proof+=$entry; Write-Telemetry
    Write-Host ($entry | ConvertTo-Json -Compress)
    if ($center -lt 50*$scale*$scale) { throw 'The actual central search box is not visible.' }
    if ($Embedded) {
        if ($left -gt 8*$scale*$scale -or $right -gt 8*$scale*$scale -or @($hits | Where-Object { $_ -in 2,8,9,20 }).Count) {
            throw 'Argus brand/caption pixels or hidden caption hit targets remain in the embedded title row.'
        }
    } elseif ($left -lt 100*$scale*$scale -or $right -lt 50*$scale*$scale) {
        throw 'Independent Argus positive control lost its own normal brand/caption pixels.'
    }
}
# Capture the real full child surface (not a simulated nav drawing). When
# AccessKit exposes its actual tab roles, assert About directly; screenshots
# remain the evidence for both independent and embedded layouts.
function Capture-ArgusNavigation([IntPtr]$Window,[string]$Stage,[bool]$Embedded) {
    $r=[ArgusDesktopProbe]::ClientScreenRect($Window)
    $screen=[Windows.Forms.Screen]::FromHandle($Window).Bounds
    if ($r.L -lt $screen.Left -or $r.T -lt $screen.Top -or $r.Rt -gt $screen.Right -or $r.B -gt $screen.Bottom) {
        throw 'Argus navigation surface not fully visible for actual screenshot.'
    }
    $bmp=[Drawing.Bitmap]::new(($r.Rt-$r.L),($r.B-$r.T))
    try {
        $g=[Drawing.Graphics]::FromImage($bmp)
        try { $g.CopyFromScreen($r.L,$r.T,0,0,$bmp.Size) } finally { $g.Dispose() }
        $bmp.Save((Join-Path $shots "$Stage-navigation.png"),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $bmp.Dispose() }
    $names=@()
    try {
        $a=[Windows.Automation.AutomationElement]::FromHandle($Window)
        $criterion=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::TabItem)
        foreach ($item in $a.FindAll([Windows.Automation.TreeScope]::Descendants,$criterion)) {
            if (-not $item.Current.IsOffscreen) { $names+=$item.Current.Name }
        }
    } catch { }
    $provider=($names -contains 'Processes' -and $names -contains 'Settings')
    $about=$names -contains 'About'
    $entry=[ordered]@{stage=$Stage;embedded=$Embedded;actual_visible_tab_names=$names;navigation_provider_confirmed=$provider;about_tab_exposed=$about;requires_screenshot_review=(-not $provider)}
    $telemetry.embedded_navigation_proof+=$entry;Write-Telemetry
    Write-Host ($entry | ConvertTo-Json -Compress)
    if ($provider -and $Embedded -eq $about) { throw 'Actual About navigation visibility violates embedded/standalone mode.' }
}
# Positive-control the actual first-run portable notice on the exact same
# unflagged executable. Use only the fixture's fresh preference file, never a
# user's profile or a written "seen" preference to suppress the notification.
function Read-PortableNoticePreference([string]$Path) {
    $doc=Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if (-not $doc.values -or -not $doc.values.PSObject.Properties['migrations']) {
        throw 'Portable notice proof requires a real initialized Argus preference store.'
    }
    $entry=$doc.values.PSObject.Properties['portable.noticed']
    return [pscustomobject]@{present=($null -ne $entry);value=if($null -ne $entry){$entry.Value}else{$null}}
}
function Get-ArgusVisibleNames([IntPtr]$Window,[string[]]$Names) {
    if (-not [ArgusDesktopProbe]::IsWindowVisible($Window)) { throw 'Argus notice observation lost the real visible target.' }
    $element=[Windows.Automation.AutomationElement]::FromHandle($Window)
    foreach($name in $Names) {
        $criterion=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$name)
        foreach($item in $element.FindAll([Windows.Automation.TreeScope]::Descendants,$criterion)) {
            if (-not $item.Current.IsOffscreen -and -not $item.Current.BoundingRectangle.IsEmpty) {
                $name
                break
            }
        }
    }
}
$portableNoticeNames=@('This is the portable version','Download from the website','Download from GitHub')
function Get-OwnedArgusNoticePreferencePath([uint32]$PidToInspect) {
    $process=Get-CimInstance Win32_Process -Filter "ProcessId=$PidToInspect"
    $id=[regex]::Match($process.CommandLine,'--identifier\s+"?(dev\.argus\.taskmanager\.mtt\.([0-9a-fA-F]{32}))')
    if (-not $id.Success -or -not $process.ExecutablePath -or
        $process.CommandLine -notmatch '(?:^|\s)--bd-explorer-embedded(?:\s|$)') {
        throw 'The actual owned Argus did not launch in the explicit embedded mode.'
    }
    $directory=Split-Path -Parent $process.ExecutablePath
    if ((Split-Path -Leaf $directory) -cne ('mtt-argus-'+$id.Groups[2].Value) -or
        (Get-FileHash -LiteralPath $process.ExecutablePath -Algorithm SHA256).Hash -ne $expectedArgusDigest) {
        throw 'Owned Argus profile does not match the exact trusted binary and isolated launch directory.'
    }
    return Join-Path (Join-Path (Join-Path $directory 'roaming') $id.Groups[1].Value) 'preferences.json'
}
function Verify-StandalonePortableNotice([IntPtr]$Window,[string]$PreferencePath) {
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $null=Wait-Until {
        if ([ArgusDesktopProbe]::Pid([ArgusDesktopProbe]::GetForegroundWindow()) -ne [ArgusDesktopProbe]::Pid($Window)) {
            throw 'Standalone Argus lost foreground during its positive notice control.'
        }
        $names=@(Get-ArgusVisibleNames $Window $portableNoticeNames)
        if ($names -contains 'Download from the website' -and $names -contains 'Download from GitHub') { $true }
    } 'unflagged standalone actual portable notice and both download buttons' 15
    $null=Wait-Until {
        if(Test-Path -LiteralPath $PreferencePath) {
            $state=Read-PortableNoticePreference $PreferencePath
            if($state.present -and $state.value -eq $true){ $true }
        }
    } 'standalone actual portable notice marked by its own profile' 8
    Capture-ArgusNavigation $Window 'standalone-portable-notice-present' $false
    $entry=[ordered]@{stage='standalone-portable-notice-present';embedded=$false;names=@(Get-ArgusVisibleNames $Window $portableNoticeNames);notice_preference_present=$true;notice_preference_value=$true;wait_ms=$watch.ElapsedMilliseconds}
    if ($entry.names -notcontains 'Download from the website' -or $entry.names -notcontains 'Download from GitHub') {
        throw 'Standalone positive control disappeared before the actual screenshot.'
    }
    $telemetry.portable_notice_proof+=$entry;Write-Telemetry
    Write-Host ($entry | ConvertTo-Json -Compress)
}
function Verify-EmbeddedPortableNotice([IntPtr]$Window,[string]$PreferencePath) {
    Ensure-Foreground
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $samples=0
    do {
        if ([ArgusDesktopProbe]::GetAncestor([ArgusDesktopProbe]::GetForegroundWindow(),2) -ne $hwnd -or
            [ArgusDesktopProbe]::Pid($Window) -ne $argusId -or
            -not [ArgusDesktopProbe]::IsWindowVisible($Window)) {
            throw 'Actual embedded Argus lost visibility, ownership or foreground during the notice observation.'
        }
        # Healthy real navigation provider prevents empty UIA from proving an absence.
        $names=@(Get-ArgusVisibleNames $Window (@('Processes','Settings')+$portableNoticeNames))
        if ($names -notcontains 'Processes' -or $names -notcontains 'Settings') {
            throw 'No healthy actual embedded Argus UIA navigation during the portable notice check.'
        }
        if (@($names | Where-Object { $_ -in $portableNoticeNames }).Count) {
            Capture 'embedded-portable-notice-unexpected'
            throw 'The embedded portable download notice is still visible.'
        }
        $state=Read-PortableNoticePreference $PreferencePath
        if ($state.present) { throw 'Embedded Argus recorded a portable notice preference instead of suppressing the notice.' }
        $samples++
        Start-Sleep -Milliseconds 250
    } while ($watch.ElapsedMilliseconds -lt 6500 -or $samples -lt 6)
    Capture-ArgusNavigation $Window 'embedded-portable-notice-absent' $true
    $entry=[ordered]@{stage='embedded-portable-notice-absent';embedded=$true;observed_ms=$watch.ElapsedMilliseconds;samples=$samples;portable_notice_matches=@();notice_preference_present=$false;notice_preference_value=$null}
    $telemetry.portable_notice_proof+=$entry;Write-Telemetry
    Write-Host ($entry | ConvertTo-Json -Compress)
}
function Verify-EmbeddedSearch([IntPtr]$Child,[string]$Stage,[string]$Query) {
    Ensure-Foreground
    $r=[ArgusDesktopProbe]::ClientScreenRect($Child)
    $scale=[ArgusDesktopProbe]::GetDpiForWindow($Child)/96.0
    $x=[int](($r.L+$r.Rt)/2); $y=$r.T+[int](24*$scale)
    if ([ArgusDesktopProbe]::Pid([ArgusDesktopProbe]::At($x,$y)) -ne [ArgusDesktopProbe]::Pid($Child)) { throw 'Actual search center is not the Argus child.' }
    [ArgusDesktopProbe]::Click($x,$y)
    [Windows.Forms.SendKeys]::SendWait('^a')
    [Windows.Forms.SendKeys]::SendWait($Query)
    Start-Sleep -Milliseconds 750
    Capture "$Stage-query"
    # The real input must accept the physical mouse/keyboard at both widths.
    # Do not confuse a painted but nonfunctional search field with success.
    $sentinel=[Guid]::NewGuid().ToString('N')
    [Windows.Forms.Clipboard]::SetText($sentinel)
    [Windows.Forms.SendKeys]::SendWait('^a')
    [Windows.Forms.SendKeys]::SendWait('^c')
    $copied=Wait-Until {
        $v=Get-Clipboard -Raw -ErrorAction SilentlyContinue
        if ($v -eq $Query) { $v }
    } "actual embedded search input roundtrip $Stage" 5
    [Windows.Forms.SendKeys]::SendWait('{END}')
    # Preserve UIA filtering evidence when the GPUI accessibility provider
    # exposes it. The actual screenshots also retain filtered rows/no-match.
    $names=@()
    try {
        $a=[Windows.Automation.AutomationElement]::FromHandle($Child)
        $all=$a.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition)
        foreach($i in $all) {
            if (-not $i.Current.IsOffscreen -and $i.Current.Name -match 'No processes match|Windows Explorer|explorer\.exe') { $names+= $i.Current.Name }
        }
    } catch { }
    $telemetry.embedded_search_proof+= [ordered]@{stage=$Stage;query=$Query;actual_clipboard=$copied;visible_uia_matches=$names}
    Write-Telemetry
    Write-Host "PASS actual embedded search typed and clipboard-confirmed: $Stage"
}
function Find-Name([string]$Name) {
    try {
        $a=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
        $criterion=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$Name)
        $element=$a.FindFirst([Windows.Automation.TreeScope]::Descendants,$criterion)
        if ($element -and -not $element.Current.IsOffscreen) { $element }
    } catch { }
}
function Click-Client([int]$X,[int]$Y,[switch]$Fast,[switch]$MeasureRelease) {
    $r=Rect $hwnd
    $sx=$r.L+$X; $sy=$r.T+$Y
    $at=[ArgusDesktopProbe]::At($sx,$sy)
    if ([ArgusDesktopProbe]::GetAncestor($at,2) -ne $hwnd) {
        throw "Refuse to click outside visible MTT at relative $X,$Y"
    }
    if ($MeasureRelease) { $script:argusClickReleaseTicks=[ArgusDesktopProbe]::ClickWithReleaseTimestamp($sx,$sy) }
    elseif ($Fast) { [ArgusDesktopProbe]::Click($sx,$sy,0,30,0) }
    else { [ArgusDesktopProbe]::Click($sx,$sy) }
}
function Ensure-Foreground {
    $shell=New-Object -ComObject WScript.Shell
    for ($i=0;$i -lt 6;$i++) {
        if ([ArgusDesktopProbe]::GetForegroundWindow() -eq $hwnd) { return }
        $null=$shell.AppActivate($app.Id)
        $null=[ArgusDesktopProbe]::SetForegroundWindow($hwnd)
        Start-Sleep -Milliseconds 400
    }
    Click-Client 500 550
    Start-Sleep -Milliseconds 450
    if ([ArgusDesktopProbe]::GetForegroundWindow() -ne $hwnd) {
        throw 'Verified MTT window did not gain foreground focus'
    }
}
function Click-Name([string]$Name,[int]$X=-1,[int]$Y=-1,[switch]$Fast,[switch]$MeasureRelease) {
    try {
        $control=Wait-Until { Find-Name $Name } "UI element $Name" 3
    } catch {
        if ($X -ge 0 -and $Y -ge 0) {
            Write-Host "UIA did not expose $Name; using calibrated relative click $X,$Y"
            Click-Client $X $Y -Fast:$Fast -MeasureRelease:$MeasureRelease
            return
        }
        throw
    }
    $r=$control.Current.BoundingRectangle
    if ($r.Width -lt 2 -or $r.Height -lt 2) { throw "No click bounds for $Name" }
    $frame=Rect $hwnd
    Click-Client ([int]($r.Left+$r.Width/2-$frame.L)) ([int]($r.Top+$r.Height/2-$frame.T)) -Fast:$Fast -MeasureRelease:$MeasureRelease
}
function Probe-Child {
    $r=Rect $hwnd
    $p=[ArgusDesktopProbe]::At([int](($r.L+$r.Rt)/2),[int](($r.T+$r.B)/2))
    $id=[ArgusDesktopProbe]::Pid($p)
    if ($id -eq $app.Id -or [ArgusDesktopProbe]::GetAncestor($p,2) -ne $hwnd) { return }
    $process=Get-Process -Id $id -ErrorAction SilentlyContinue
    if ($process.ProcessName -eq 'argus') { $p }
}
function Explorer-Closes {
    $root=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
    $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,'Close tab')
    $mttRect=Rect $hwnd
    $maxY=$mttRect.T+50*[ArgusDesktopProbe]::GetDpiForWindow($hwnd)/96
    foreach ($control in $root.FindAll([Windows.Automation.TreeScope]::Descendants,$condition)) {
        if (-not $control.Current.IsOffscreen -and $control.Current.IsEnabled -and
            $control.Current.BoundingRectangle.Top -lt $maxY) { $control }
    }
}
function Close-ExplorerTabs([uint32]$ExpectedArgusId) {
    if (@(Explorer-Closes).Count -eq 0) { throw 'Expected actual Explorer tabs before closing them.' }
    for ($i=0;$i -lt 30;$i++) {
        $controls=@(Explorer-Closes)
        if ($controls.Count -eq 0) { break }
        $r=$controls[0].Current.BoundingRectangle
        $frame=Rect $hwnd
        Click-Client ([int]($r.Left+$r.Width/2-$frame.L)) ([int]($r.Top+$r.Height/2-$frame.T))
        $null=Wait-Until { $app.HasExited -or @(Explorer-Closes).Count -lt $controls.Count } 'Explorer tab actually removed' 5
        if ($app.HasExited) { throw 'Closing the last Explorer tab exited while Task Manager remained open.' }
    }
    if (@(Explorer-Closes).Count -ne 0) { throw 'Explorer tabs remain.' }
    $visible=Wait-Until {
        $h=Probe-Child
        if ($h -and [ArgusDesktopProbe]::Pid($h) -eq $ExpectedArgusId) { $h }
    } 'sole Task Manager remains visible in the same MTT process' 5
    $close=(Find-Name 'Close Task Manager').Current.BoundingRectangle
    $plus=(Find-Name 'New tab').Current.BoundingRectangle
    $gap=$plus.Left-$close.Right
    if ($gap -lt -3 -or $gap -gt (36*[ArgusDesktopProbe]::GetDpiForWindow($hwnd)/96)) {
        throw "An invisible Explorer tab still occupies space before the plus button: $gap pixels."
    }
    $visible
}
function Open-FirstExplorer {
    Click-Name 'New tab'
    $null=Wait-Until { Find-Name 'Explorer' } 'actual Explorer option in the plus popup'
    Click-Name 'Explorer'
    $null=Wait-Until { @(Explorer-Closes).Count -eq 1 -and -not (Probe-Child) } 'one real Explorer tab reopened and selected' 8
}
function Assert-ReopenedExplorer([string]$ExpectedPath) {
    Ensure-Foreground
    # The actual visible breadcrumb is generated from current_path, while the
    # row widget exposes the name of a rendered listing item. A clipboard
    # sentinel after Ctrl+L is not a valid folder probe when keyboard focus
    # has not yet returned from the embedded native child. Verify the full
    # path through the real accessible navigation controls instead of assuming
    # that an unrelated keyboard shortcut changed the clipboard.
    $drive=[IO.Path]::GetPathRoot($ExpectedPath).TrimEnd('\')
    $segments=@($ExpectedPath.Substring($drive.Length).Trim('\').Split('\') | Where-Object { $_ })
    $observed=Wait-Until {
        try {
            $root=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
            $buttons=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::Button)
            $frame=Rect $hwnd
            $scale=[ArgusDesktopProbe]::GetDpiForWindow($hwnd)/96.0
            $breadcrumbs=@($root.FindAll([Windows.Automation.TreeScope]::Descendants,$buttons) | ForEach-Object {
                $item=$_; $rect=$item.Current.BoundingRectangle
                if ($item.Current.ProcessId -eq $app.Id -and -not $item.Current.IsOffscreen -and $rect.Width -gt 2 -and
                    $rect.Top -ge ($frame.T+37*$scale) -and $rect.Bottom -le ($frame.T+86*$scale)) {
                    [pscustomobject]@{name=$item.Current.Name;left=$rect.Left;top=$rect.Top;right=$rect.Right;bottom=$rect.Bottom}
                }
            } | Sort-Object left)
            $leaf=$segments[-1]
            # The tab title has the same text but is in the upper row, outside
            # this breadcrumb band. Ensure drive letter and every component
            # appear in order in the same row, with the final actual folder.
            $driveItem=$breadcrumbs | Where-Object {$_.name -ieq $drive -or $_.name.EndsWith("($drive)",[StringComparison]::OrdinalIgnoreCase)} | Select-Object -First 1
            if (-not $driveItem) { return }
            $right=$driveItem.right
            $matched=@($driveItem)
            foreach ($segment in $segments) {
                $part=$breadcrumbs | Where-Object {$_.left -ge ($right-2) -and $_.name -ieq $segment} | Select-Object -First 1
                if (-not $part) { return }
                $matched+= $part
                $right=$part.right
            }
            if ($matched[-1].name -ine $leaf) { return }
            $item=Find-Name 'synthetic.txt'
            if (-not $item -or $item.Current.ProcessId -ne $app.Id -or $item.Current.BoundingRectangle.Top -lt ($frame.T+100*$scale)) { return }
            $sentinel=$item.Current.BoundingRectangle
            [pscustomobject]@{
                expectedPath=$ExpectedPath; observedDrive=$driveItem.name
                observedSegments=@($matched | ForEach-Object name)
                breadcrumbBounds=$matched; visibleFixtureRow=$item.Current.Name
                fixtureRowBounds=@($sentinel.Left,$sentinel.Top,$sentinel.Right,$sentinel.Bottom)
                foregroundHwnd=$hwnd.ToInt64(); pid=$app.Id; explorerTabs=@(Explorer-Closes).Count
            }
        } catch { Write-Host "Breadcrumb observation pending: $($_.Exception.Message)" }
    } 'real complete current-folder breadcrumb and visible fixture row' 10
    $observed | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $shots 'restored-current-path-ui.json') -Encoding UTF8
    Write-Host "PASS actual restored current path: $($observed.observedSegments -join ' > '), fixture row $($observed.visibleFixtureRow)"
    # Wait for the ordinary asynchronous preference writer, then check the
    # actual active view (not only the seeded global default) and preview flag.
    Start-Sleep -Milliseconds 1600
    @'
import os, sqlite3
with sqlite3.connect(os.environ["MTT_ARGUS_TEST_STATE"]) as db:
    prefs=dict(db.execute("SELECT key,value FROM user_preferences WHERE key IN ('dual_panel_active_view_mode','show_preview_panel')"))
assert prefs.get('dual_panel_active_view_mode')=='list', prefs
assert prefs.get('show_preview_panel')=='false', prefs
print("Actual reopened active view list, preview panel off:",prefs)
'@ | python -
    if ($LASTEXITCODE) { throw 'The reopened Explorer did not preserve its actual list view and preview-off preference.' }
}
function Invoke-ExactMttTrayExit {
    # The public product defines one stable notification GUID. Use the live
    # Shell rectangle, not a global icon-name search or synthetic IPC exit.
    $mttTrayGuid=[Guid]'664bb25c-9eef-47ef-9459-15ad93815cd8'
    $null=Wait-Until { [ArgusDesktopProbe]::TrayResult($mttTrayGuid) -eq 0 } 'exact BD Explorer tray GUID registered' 10
    $bar=[ArgusDesktopProbe]::FindWindow('Shell_TrayWnd',$null)
    $menu=[IntPtr]::Zero
    $caret=Find-TrayOverflowButton
    $openedOverflow=$false
    for ($attempt=0;$attempt -lt 3;$attempt++) {
        $r=[ArgusDesktopProbe]::TrayRect($mttTrayGuid)
        $x=[int](($r.L+$r.Rt)/2); $y=[int](($r.T+$r.B)/2)
        $hit=[ArgusDesktopProbe]::At($x,$y)
        $root=[ArgusDesktopProbe]::GetAncestor($hit,2)
        $shellOwned=($bar -ne [IntPtr]::Zero -and [ArgusDesktopProbe]::Pid($root) -eq [ArgusDesktopProbe]::Pid($bar))
        $caretHit=$false
        if ($caret -and -not $caret.Current.IsOffscreen) {
            $cb=$caret.Current.BoundingRectangle
            $caretHit=($x -ge $cb.Left -and $x -lt $cb.Right -and $y -ge $cb.Top -and $y -lt $cb.Bottom)
        }
        Write-Host "Exact tray GUID rect $($r.L),$($r.T),$($r.Rt),$($r.B); hit class=$([ArgusDesktopProbe]::WindowClass($root)); shellOwned=$shellOwned; onOverflowCaret=$caretHit"
        if ($caretHit) {
            if(-not $shellOwned -or $root -ne $bar) { throw 'Exact overflow caret does not belong to actual Shell tray.' }
            [ArgusDesktopProbe]::Click($x,$y)
            $openedOverflow=$true
            Start-Sleep -Milliseconds 650
            Capture-ActualDesktop 'resident-tray-overflow-open'
            continue
        }
        if (-not $shellOwned -or $r.Rt -le $r.L -or $r.B -le $r.T) { throw 'Tray GUID target does not belong to verified Shell process.' }
        $rootRect=Rect $root
        $isActualIconRect=($r.L -ge $rootRect.L -and $r.T -ge $rootRect.T -and $r.Rt -le $rootRect.Rt -and $r.B -le $rootRect.B)
        if (-not $isActualIconRect -or ($root -ne $bar -and -not $openedOverflow -and $root -ne (Find-VisibleTrayOverflow))) {
            throw 'Tray GUID rect does not correspond to actual visible Shell icon or opened overflow panel.'
        }
        # Genuine physical click on the exact registered GUID; the product
        # supports both right-click and a delayed single left click.
        if($attempt -eq 2){ [ArgusDesktopProbe]::Click($x,$y) }
        else {
            if(-not [ArgusDesktopProbe]::SetCursorPos($x,$y)) { throw 'Could not position actual tray cursor.' }
            Start-Sleep -Milliseconds 150
            $position=New-Object 'ArgusDesktopProbe+P'
            if(-not [ArgusDesktopProbe]::GetCursorPos([ref]$position) -or $position.X -ne $x -or $position.Y -ne $y) { throw 'Actual tray pointer clamped.' }
            [ArgusDesktopProbe]::mouse_event(8,0,0,0,[UIntPtr]::Zero)
            Start-Sleep -Milliseconds 110
            [ArgusDesktopProbe]::mouse_event(16,0,0,0,[UIntPtr]::Zero)
        }
        try {
            $menu=Wait-Until {
                # Native popup explicitly has title BD Explorer. A PowerShell
                # null converted to an empty string cannot match a titled
                # window. Also inspect the genuinely foreground root from this
                # exact PID/class, never a Shell or unrelated popup.
                $h=[ArgusDesktopProbe]::FindWindow('MTT.FileManager.TrayPopup','BD Explorer')
                if ($h -eq [IntPtr]::Zero) { $h=[ArgusDesktopProbe]::GetAncestor([ArgusDesktopProbe]::GetForegroundWindow(),2) }
                if ($h -ne [IntPtr]::Zero -and [ArgusDesktopProbe]::Pid($h) -eq $app.Id -and
                    [ArgusDesktopProbe]::WindowClass($h) -ceq 'MTT.FileManager.TrayPopup' -and
                    [ArgusDesktopProbe]::IsWindowVisible($h)) { $h }
            } 'actual tray instance menu for the verified MTT PID' 5
        } catch { $menu=[IntPtr]::Zero; Write-Warning "Actual verified product menu not yet visible: $($_.Exception.Message)" }
        if ($menu -ne [IntPtr]::Zero) { break }
    }
    if ($menu -eq [IntPtr]::Zero) { throw 'Could not reach actual tray menu from exact BD Explorer GUID and PID.' }
    Capture-ActualDesktop 'resident-tray-actual-product-popup'
    # Source popup/layout.rs: fixed two 24-logical-pixel footer rows.
    # Click the actual bottom "Exit application" row (not an instance
    # close glyph or a synthetic exit event). Capture the verified native
    # popup first and require same-PID physical hit.
    $rect=Rect $menu
    $scale=[ArgusDesktopProbe]::GetDpiForWindow($menu)/96.0
    $x=[int]($rect.L+90*$scale); $y=[int]($rect.B-12*$scale)
    $at=[ArgusDesktopProbe]::At($x,$y)
    if ([ArgusDesktopProbe]::GetAncestor($at,2) -ne $menu -or [ArgusDesktopProbe]::Pid($at) -ne $app.Id) {
        throw 'Refusing to click Exit application outside the exact MTT menu.'
    }
    [ArgusDesktopProbe]::Click($x,$y)
    $null=Wait-Until { -not [ArgusDesktopProbe]::IsWindowVisible($menu) } 'actual Exit application menu command consumed' 5
}
$script:closeTimingFailures=@()
$script:closeSampler=$null
function Start-CloseSampler([IntPtr]$Child,[uint32]$ChildPid) {
    $script:closeSampler=[ArgusDesktopProbe+CloseSampler]::new($hwnd,$Child,[uint32]$app.Id,$ChildPid)
}
function Report-CloseSampler([string]$Path,[long]$TriggerTicks,[switch]$RecordOnly) {
    if (-not $script:closeSampler) { return }
    try {
        Start-Sleep -Milliseconds 100
        $samples=@($script:closeSampler.Finish())
        $frequency=[Diagnostics.Stopwatch]::Frequency
        if ($samples.Count -lt 2 -or $samples[0].StartTicks -ge $TriggerTicks) { throw 'No native visibility baseline before close input.' }
        $firstRoot=@($samples | Where-Object { $_.RootTicks -ge $TriggerTicks -and -not $_.RootVisual }) | Select-Object -First 1
        $firstRootRaw=@($samples | Where-Object { $_.RootTicks -ge $TriggerTicks -and -not $_.RootRawVisible }) | Select-Object -First 1
        $firstChild=@($samples | Where-Object { $_.ChildTicks -ge $TriggerTicks -and -not $_.ChildVisual }) | Select-Object -First 1
        $firstTop=@($samples | Where-Object { $_.TopTicks -ge $TriggerTicks -and $_.RootTop.Count -eq 0 -and $_.ChildTop.Count -eq 0 }) | Select-Object -First 1
        $firstUserTop=@($samples | Where-Object { $_.TopTicks -ge $TriggerTicks -and $_.RootUserTop.Count -eq 0 -and $_.ChildTop.Count -eq 0 }) | Select-Object -First 1
        $firstExit=@($samples | Where-Object { $_.ExitTicks -ge $TriggerTicks -and $_.ProcessExited }) | Select-Object -First 1
        $lastTop=@($samples | Where-Object { $_.TopTicks -ge $TriggerTicks -and ($_.RootTop.Count -or $_.ChildTop.Count) }) | Select-Object -Last 1
        $maxGap=0.0
        for ($i=1;$i -lt $samples.Count;$i++) { $maxGap=[Math]::Max($maxGap,($samples[$i].RootTicks-$samples[$i-1].RootTicks)*1000.0/$frequency) }
        $summary=[ordered]@{
            path=$Path; triggerTicks=$TriggerTicks; qpcFrequency=$frequency; samples=$samples.Count
            rootVisualGone_ms=if($firstRoot){[Math]::Round(($firstRoot.RootTicks-$TriggerTicks)*1000.0/$frequency,1)}else{$null}
            rootRawVisibilityGone_ms=if($firstRootRaw){[Math]::Round(($firstRootRaw.RootTicks-$TriggerTicks)*1000.0/$frequency,1)}else{$null}
            childVisualGone_ms=if($firstChild){[Math]::Round(($firstChild.ChildTicks-$TriggerTicks)*1000.0/$frequency,1)}else{$null}
            topLevelAllGone_ms=if($firstTop){[Math]::Round(($firstTop.TopTicks-$TriggerTicks)*1000.0/$frequency,1)}else{$null}
            userTopLevelAllGone_ms=if($firstUserTop){[Math]::Round(($firstUserTop.TopTicks-$TriggerTicks)*1000.0/$frequency,1)}else{$null}
            mainExitObserved_ms=if($firstExit){[Math]::Round(($firstExit.ExitTicks-$TriggerTicks)*1000.0/$frequency,1)}else{$null}
            lastVisibleTopLevel=$lastTop
            maximumRootSampleGap_ms=[Math]::Round($maxGap,1)
            maximumSampleCallDuration_ms=[Math]::Round((@($samples | ForEach-Object { ($_.ExitTicks-$_.StartTicks)*1000.0/$frequency }) | Measure-Object -Maximum).Maximum,1)
            note='Native independent 10ms polling; root and child visual means WS_VISIBLE through parents and not DWM-cloaked; each top-level list includes exact owned PID classes and handles. Individual observations are upper bounds.'
        }
        [ordered]@{summary=$summary; trace=$samples} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $shots ("close-timing-$Path.json")) -Encoding UTF8
        Write-Host ("Native split observation " + ($summary | ConvertTo-Json -Depth 6 -Compress))
        if ($null -eq $summary.rootVisualGone_ms -or $summary.rootVisualGone_ms -gt 500 -or
            $null -eq $summary.childVisualGone_ms -or $summary.childVisualGone_ms -gt 500 -or
            $null -eq $summary.userTopLevelAllGone_ms -or $summary.userTopLevelAllGone_ms -gt 500) {
            $detail="${Path}: native user visual concealment bound failed (root=$($summary.rootVisualGone_ms), child=$($summary.childVisualGone_ms), all user windows=$($summary.userTopLevelAllGone_ms) ms)"
            if ($CloseTimingDiagnostic -or $RecordOnly) { $script:closeTimingFailures+= $detail; Write-Warning $detail } else { throw $detail }
        }
    } finally { $script:closeSampler.Dispose(); $script:closeSampler=$null }
}
function Save-HelperRegion([ArgusDesktopProbe+R]$Rect,[string]$Name) {
    $w=$Rect.Rt-$Rect.L; $h=$Rect.B-$Rect.T
    if ($w -le 0 -or $h -le 0) { return }
    $screen=[Windows.Forms.Screen]::PrimaryScreen.Bounds
    if ($Rect.L -lt $screen.Left -or $Rect.T -lt $screen.Top -or $Rect.Rt -gt $screen.Right -or $Rect.B -gt $screen.Bottom) { return }
    $bitmap=[Drawing.Bitmap]::new($w,$h)
    try {
        $g=[Drawing.Graphics]::FromImage($bitmap)
        try { $g.CopyFromScreen($Rect.L,$Rect.T,0,0,$bitmap.Size) } finally { $g.Dispose() }
        $path=Join-Path $shots "$Name.png"
        $bitmap.Save($path,[Drawing.Imaging.ImageFormat]::Png)
        return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
    } finally { $bitmap.Dispose() }
}
function Observe-Close([string]$Path,[long]$ReleaseTicks,[IntPtr]$OwnedWindow,[uint32]$OwnedPid) {
    $timer=[Diagnostics.Stopwatch]::StartNew()
    $hiddenTicks=0L
    $helperRect=$null; $helperBefore=$null
    while ($timer.Elapsed.TotalSeconds -lt 12) {
        $rootVisible=[ArgusDesktopProbe]::IsWindowVisible($hwnd)
        $ownedVisible=$OwnedWindow -ne [IntPtr]::Zero -and [ArgusDesktopProbe]::IsWindowVisible($OwnedWindow)
        $ownedPopupCount=if ($OwnedPid) { [ArgusDesktopProbe]::VisibleTopLevelCount($OwnedPid) } else { 0 }
        if (-not $hiddenTicks -and -not $rootVisible -and -not $ownedVisible -and
            [ArgusDesktopProbe]::VisibleMttUserTopLevelCount([uint32]$app.Id) -eq 0 -and $ownedPopupCount -eq 0) {
            $hiddenTicks=[Diagnostics.Stopwatch]::GetTimestamp()
            if ($script:closeSampler -and $Path -eq 'actual-main-X-visible-Argus') {
                $helperRect=[ArgusDesktopProbe]::VerifiedWinitHelperRect([uint32]$app.Id)
                $helperBefore=Save-HelperRegion $helperRect '08-winit-composited-while-present'
                $live=[ArgusDesktopProbe]::VerifiedWinitHelperRect([uint32]$app.Id)
                if ($live.Rt -le $live.L -or $live.B -le $live.T) { $helperBefore=$null }
            }
        }
        if ($hiddenTicks -and $app.HasExited) { break }
        Start-Sleep -Milliseconds 15
    }
    $exitObserved=$app.HasExited
    $exitedTicks=[Diagnostics.Stopwatch]::GetTimestamp()
    if ($script:closeSampler) { Report-CloseSampler $Path $ReleaseTicks }
    if ($helperBefore -and $exitObserved) {
        $helperAfter=Save-HelperRegion $helperRect '08-winit-composited-after-exit'
        Write-Host "Supplemental physical screen-pixel crop while helper remained WS_VISIBLE vs after exit: before=$helperBefore after=$helperAfter identical=$($helperBefore -ceq $helperAfter)."
    }
    if (-not $hiddenTicks) { throw "$Path did not conceal the actual main/owned windows." }
    if (-not $exitObserved) { throw "$Path did not exit within 12 seconds." }
    $hideMs=[Math]::Round(($hiddenTicks-$ReleaseTicks)*1000.0/[Diagnostics.Stopwatch]::Frequency,1)
    $exitMs=[Math]::Round(($exitedTicks-$ReleaseTicks)*1000.0/[Diagnostics.Stopwatch]::Frequency,1)
    $telemetry.close_proof+= [ordered]@{
        path=$Path; mouseReleaseToAllWindowsHidden_ms=$hideMs; mouseReleaseToMttExit_ms=$exitMs
        note='Observed upper bounds from real trigger, 15 ms polling; actual windows hidden or destroyed; only exact owned PIDs counted. Exclude solely the verified tiny layered Winit event target with matching nonvisual styles and alpha state from MTT user-visible windows; count every actual Argus window.'
    }
    Write-Telemetry
    Write-Host "$Path native windows hidden $hideMs ms; MTT exit observed $exitMs ms."
    if ($hideMs -gt 500) {
        if ($CloseTimingDiagnostic) { $script:closeTimingFailures+= "${Path}: original all-window 500 ms bound failed ($hideMs ms)" }
        else { throw "$Path visual close exceeded the 500 ms bound ($hideMs ms)." }
    }
}
function Ensure-FullyOnscreenResident {
    # The runner desktop is only 1024x768. A normal initial/reopened app
    # can extend beyond its right/bottom edge, making physical X impossible.
    # Move/resize only this verified visible test window, not user settings
    # or the app's behavior. Do not touch hidden startup before its proof.
    if ($app.HasExited -or [ArgusDesktopProbe]::Pid($hwnd) -ne $app.Id -or
        -not [ArgusDesktopProbe]::IsWindowVisible($hwnd)) { throw 'Refusing to place an unverified or hidden test HWND.' }
    $wa=[Windows.Forms.Screen]::FromHandle($hwnd).WorkingArea
    $r=Rect $hwnd
    if ($r.L -lt $wa.Left -or $r.T -lt $wa.Top -or $r.Rt -gt $wa.Right -or $r.B -gt $wa.Bottom) {
        $width=[Math]::Min(900,$wa.Width-40);$height=[Math]::Min(620,$wa.Height-40)
        if (-not [ArgusDesktopProbe]::SetWindowPos($hwnd,[IntPtr]::Zero,$wa.Left+20,$wa.Top+20,$width,$height,0x0014)) {
            throw 'Could not place verified visible MTT wholly inside disposable desktop.'
        }
    }
    $null=Wait-Until {
        $bounds=Rect $hwnd
        if($bounds.L -ge $wa.Left -and $bounds.T -ge $wa.Top -and
           $bounds.Rt -le $wa.Right -and $bounds.B -le $wa.Bottom -and [ArgusDesktopProbe]::Responds($hwnd)) { $true }
    } 'verified visible test HWND inside monitor work area' 5
    Ensure-Foreground
    Start-Sleep -Milliseconds 700
    $r=Rect $hwnd
    Write-Host "Actual visible test bounds $($r.L),$($r.T),$($r.Rt),$($r.B), desktop work area $($wa.Left),$($wa.Top),$($wa.Right),$($wa.Bottom)"
}
function Capture-ActualDesktop([string]$Name) {
    $screen=[Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bm=[Drawing.Bitmap]::new($screen.Width,$screen.Height)
    try {
        $graphics=[Drawing.Graphics]::FromImage($bm)
        try { $graphics.CopyFromScreen($screen.Left,$screen.Top,0,0,$bm.Size) } finally { $graphics.Dispose() }
        $bm.Save((Join-Path $shots "$Name.png"),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $bm.Dispose() }
}
# COM IFileOperation may display its native prompt in another process. Never
# choose any dialog by coordinates/name alone: anchor ownership, foreground
# HWND, actual synthetic source/destination/name, enabled UIA Skip, and the
# current native hit target. Record the exact identity even on rejection.
$script:conflictCandidateEvidence=$null
$script:conflictBaselineHandles=$null
function Normalize-ConflictName([string]$Text) {
    if (-not $Text) { return '' }
    return (($Text -replace '\s+',' ').Trim())
}
function Find-NativeConflictSkip {
    try {
        if (-not $app -or $app.HasExited -or $hwnd -eq [IntPtr]::Zero -or
            [ArgusDesktopProbe]::Pid($hwnd) -ne $app.Id) { return }
        $dialog=[ArgusDesktopProbe]::GetForegroundWindow()
        if ($dialog -eq [IntPtr]::Zero -or $dialog -eq $hwnd -or
            [ArgusDesktopProbe]::GetAncestor($dialog,2) -ne $dialog -or
            -not [ArgusDesktopProbe]::IsWindowVisible($dialog) -or
            [ArgusDesktopProbe]::NativeTitle($dialog) -cne 'Replace or Skip Files') { return }
        $dialogPid=[ArgusDesktopProbe]::Pid($dialog)
        $rootOwner=[ArgusDesktopProbe]::GetAncestor($dialog,3)
        $chain=@([ArgusDesktopProbe]::NativeOwnerChain($dialog))
        $owns=($rootOwner -eq $hwnd -or ($chain -contains $hwnd))
        $observedNew=($null -ne $script:conflictBaselineHandles -and
            $script:conflictBaselineHandles.Count -gt 0 -and -not ($script:conflictBaselineHandles -contains $dialog))
        $unownedNative=($rootOwner -eq $dialog -and $chain.Count -eq 1 -and $chain[0] -eq $dialog)
        $evidence=[ordered]@{appHwnd=$hwnd.ToInt64();appPid=$app.Id;foregroundDialogHwnd=$dialog.ToInt64();dialogPid=$dialogPid;
            title=[ArgusDesktopProbe]::NativeTitle($dialog);dialogClass=[ArgusDesktopProbe]::WindowClass($dialog);
            rootOwner=$rootOwner.ToInt64();ownerChain=@($chain|ForEach-Object{@{hwnd=$_.ToInt64();pid=[ArgusDesktopProbe]::Pid($_)}});ownedByExactRoot=$owns;
            nativeUnowned=$unownedNative;newSincePasteBaseline=$observedNew;baselineHwndCount=@($script:conflictBaselineHandles).Count;
            rootUiaPid=$null;rootNativeHwnd=$null;controls=@();sourceMatched=$false;destinationMatched=$false;fileMatched=$false;
            sourcePathExact=$false;destinationPathExact=$false;fileQuestionExact=$false;skipCandidates=0;authorization=$null;status='ownership-check'}
        $script:conflictCandidateEvidence=$evidence
        if (-not $dialogPid) { return }

        $root=[Windows.Automation.AutomationElement]::FromHandle($dialog)
        if (-not $root) { $evidence.status='missing-uia-root';return }
        $evidence.rootUiaPid=$root.Current.ProcessId
        $evidence.rootNativeHwnd=$root.Current.NativeWindowHandle
        $evidence.status='uia-root-check'
        if ([IntPtr]$root.Current.NativeWindowHandle -ne $dialog) { return }
        $nativeRect=Rect $dialog
        $controls=@(); $choices=@(); $labels=@()
        foreach ($e in $root.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition)) {
            try {
                $current=$e.Current
                $name=Normalize-ConflictName $current.Name
                $help=Normalize-ConflictName $current.HelpText
                $value=''
                $pattern=$null
                if($e.TryGetCurrentPattern([Windows.Automation.ValuePattern]::Pattern,[ref]$pattern)){
                    $value=Normalize-ConflictName $pattern.Current.Value
                }
                $r=$current.BoundingRectangle
                $visible=(-not $current.IsOffscreen -and $r.Width -gt 0 -and $r.Height -gt 0)
                $info=[ordered]@{name=$name;helpText=$help;value=$value;controlType=$current.ControlType.ProgrammaticName;
                    automationId=$current.AutomationId;uiaPid=$current.ProcessId;nativeHwnd=$current.NativeWindowHandle;
                    enabled=$current.IsEnabled;offscreen=$current.IsOffscreen;
                    left=$r.Left;top=$r.Top;width=$r.Width;height=$r.Height}
                $controls+= $info
                if(-not $current.IsOffscreen) {
                    foreach($v in @($name,$help,$value)){if($v){$labels+= $v}}
                    if($current.ProcessId -eq $app.Id -and $visible -and $current.IsEnabled) {
                        if($current.ControlType -eq [Windows.Automation.ControlType]::Hyperlink -and
                            $current.AutomationId -ceq 'eltFirstLocation' -and $name -ceq $source.Name -and
                            $current.HelpText -ieq $source.FullName) {
                            $evidence.sourcePathExact=$true
                        }
                        if($current.ControlType -eq [Windows.Automation.ControlType]::Hyperlink -and
                            $current.AutomationId -ceq 'eltSecondLocation' -and $name -ceq $dest.Name -and
                            $current.HelpText -ieq $dest.FullName) {
                            $evidence.destinationPathExact=$true
                        }
                        if($current.ControlType -eq [Windows.Automation.ControlType]::Text -and
                            $current.AutomationId -ceq 'eltConflictInterruptDescription' -and
                            $name -ceq ('The destination already has a file named "{0}"' -f [IO.Path]::GetFileName($from))) {
                            $evidence.fileQuestionExact=$true
                        }
                    }
                }
                $invoke=$null
                $isAction=($current.ControlType -eq [Windows.Automation.ControlType]::Button -or
                    $current.ControlType -eq [Windows.Automation.ControlType]::Hyperlink -or
                    $e.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern,[ref]$invoke))
                if ($name -ceq 'Skip this file' -and $isAction -and $current.IsEnabled -and $visible -and
                    $r.Width -gt 2 -and $r.Height -gt 2 -and
                    $r.Left -ge $nativeRect.L -and $r.Top -ge $nativeRect.T -and
                    $r.Right -le $nativeRect.Rt -and $r.Bottom -le $nativeRect.B) {
                    $x=[int]($r.Left+$r.Width/2); $y=[int]($r.Top+$r.Height/2)
                    $hit=[ArgusDesktopProbe]::At($x,$y)
                    if([ArgusDesktopProbe]::GetAncestor($hit,2) -eq $dialog -and [ArgusDesktopProbe]::Pid($hit) -eq $dialogPid){
                        $choices+= [pscustomobject]@{Element=$e;Rect=$r;UiaPid=$current.ProcessId;Hit=$hit;X=$x;Y=$y;Info=$info}
                    }
                }
            } catch {}
        }
        $evidence.controls=$controls
        $payload=$labels -join ' '
        # Neither a generic conflict title nor the Skip verb suffices. The
        # actual fixture path labels and filename must come from visible UIA.
        $evidence.sourceMatched=($payload -cmatch ('(?<![A-Za-z0-9_.-])'+[regex]::Escape($source.Name)+'(?![A-Za-z0-9_.-])'))
        $evidence.destinationMatched=($payload -cmatch ('(?<![A-Za-z0-9_.-])'+[regex]::Escape($dest.Name)+'(?![A-Za-z0-9_.-])'))
        $evidence.fileMatched=($payload -cmatch ('(?<![A-Za-z0-9_.-])'+[regex]::Escape([IO.Path]::GetFileName($from))+'(?![A-Za-z0-9_.-])'))
        $evidence.skipCandidates=$choices.Count
        $evidence.status='fixture-and-control-check'
        if (-not ($evidence.sourceMatched -and $evidence.destinationMatched -and $evidence.fileMatched) -or $choices.Count -ne 1) { return }
        $choice=$choices[0]
        # Observed Windows Shell OperationStatusWindow can be native-unowned
        # despite IFileOperation::SetOwnerWindow. Never accept a generic
        # same-title prompt: the alternate authorization is limited to the
        # newly created exact same-process fixture window with the full
        # accessible synthetic paths, exact question/control IDs, and hit PID.
        $sameProcessUnowned=($unownedNative -and $observedNew -and
            $dialogPid -eq $app.Id -and $evidence.rootUiaPid -eq $app.Id -and
            $choice.UiaPid -eq $app.Id -and [ArgusDesktopProbe]::Pid($choice.Hit) -eq $app.Id -and
            $evidence.dialogClass -ceq 'OperationStatusWindow' -and
            $evidence.sourcePathExact -and $evidence.destinationPathExact -and $evidence.fileQuestionExact -and
            $choice.Info.automationId -ceq 'IdTileKeepDest' -and $choice.Info.controlType -ceq 'ControlType.Button')
        if (-not ($owns -or $sameProcessUnowned)) { return }
        $evidence.authorization=if($owns){'exact-native-owner-chain'}else{'new-unowned-same-process-exact-uia-fixture'}
        $evidence.status='verified'
        $evidence.skipUiaPid=$choice.UiaPid
        $evidence.skip=$choice.Info
        $evidence.hitHwnd=$choice.Hit.ToInt64()
        $evidence.hitPid=[ArgusDesktopProbe]::Pid($choice.Hit)
        return [pscustomobject]@{Dialog=$dialog;DialogPid=$dialogPid;Element=$choice.Element;Rect=$choice.Rect;X=$choice.X;Y=$choice.Y;Evidence=$evidence}
    } catch {
        if($script:conflictCandidateEvidence) { $script:conflictCandidateEvidence.status='uia-read-error';$script:conflictCandidateEvidence.error=$_.Exception.Message }
    }
}
function Sample-ActualCloseHover([string]$Stage) {
    $target=[ArgusDesktopProbe]::MainClosePoint($hwnd)
    $cursor=New-Object 'ArgusDesktopProbe+P'
    if (-not [ArgusDesktopProbe]::GetCursorPos([ref]$cursor)) { throw 'Cannot sample actual cursor.' }
    $b=[Drawing.Bitmap]::new(30,24)
    try {
        $g=[Drawing.Graphics]::FromImage($b)
        try { $g.CopyFromScreen($target.X-15,$target.Y-12,0,0,$b.Size) } finally { $g.Dispose() }
        $red=0
        for($x=0;$x -lt $b.Width;$x++) { for($y=0;$y -lt $b.Height;$y++) {
            $pixel=$b.GetPixel($x,$y)
            if ($pixel.R -eq 232 -and $pixel.G -eq 17 -and $pixel.B -eq 35) { $red++ }
        }}
        $b.Save((Join-Path $shots "hover-$Stage.png"),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $b.Dispose() }
    $result=[ordered]@{stage=$Stage;cursorX=$cursor.X;cursorY=$cursor.Y;actualCloseX=$target.X;actualCloseY=$target.Y;exactCloseHoverRedPixels=$red;totalPixels=720}
    Write-Host ("Actual physical hover observation " + ($result|ConvertTo-Json -Compress))
    $telemetry.resident_proof+=$result
    Write-Telemetry
    return $result
}
function Assert-StationaryClosePointer {
    $target=[ArgusDesktopProbe]::MainClosePoint($hwnd)
    $point=New-Object 'ArgusDesktopProbe+P'
    if(-not [ArgusDesktopProbe]::GetCursorPos([ref]$point) -or
       $point.X -ne $target.X -or $point.Y -ne $target.Y -or
       [ArgusDesktopProbe]::NativeHitTest($hwnd,$target.X,$target.Y) -ne 1) {
        throw 'The second physical close is not a true stationary same-coordinate HTCLIENT regression.'
    }
    Write-Host "Stationary physical X precondition confirmed: actual cursor $($point.X),$($point.Y), HTCLIENT."
}
function Assert-ActualCloseHoverAfterClientMotion {
    $target=[ArgusDesktopProbe]::MainClosePoint($hwnd)
    $scale=[ArgusDesktopProbe]::GetDpiForWindow($hwnd)/96.0
    # The adjacent Maximize button is HTCLIENT, unlike the caption drag
    # strip. Verify both actual points against WM_NCHITTEST before movement.
    $awayX=$target.X-[int][Math]::Round(46*$scale);$awayY=$target.Y
    if([ArgusDesktopProbe]::NativeHitTest($hwnd,$awayX,$awayY) -ne 1 -or
       [ArgusDesktopProbe]::NativeHitTest($hwnd,$target.X,$target.Y) -ne 1 -or
       [ArgusDesktopProbe]::GetAncestor([ArgusDesktopProbe]::At($awayX,$awayY),2) -ne $hwnd) {
        throw 'The adjacent physical move point is not an actual client window-control target.'
    }
    if(-not [ArgusDesktopProbe]::SetCursorPos($awayX,$awayY)) { throw 'Could not move to adjacent verified HTCLIENT button.' }
    Start-Sleep -Milliseconds 350
    $away=Sample-ActualCloseHover 'verified-HTCLIENT-maximize-away'
    if($away.cursorX -ne $awayX -or $away.cursorY -ne $awayY) { throw 'Actual client movement clipped.' }
    if(-not [ArgusDesktopProbe]::SetCursorPos($target.X,$target.Y)) { throw 'Could not move back to verified HTCLIENT close.' }
    Start-Sleep -Milliseconds 650
    $back=Sample-ActualCloseHover 'verified-HTCLIENT-X-return'
    if($back.cursorX -ne $target.X -or $back.cursorY -ne $target.Y -or $back.exactCloseHoverRedPixels -lt 100) {
        throw 'Actual client motion did not produce visible X hover.'
    }
    Write-Host 'PASS physical motion between actual HTCLIENT window controls restores painted Close hover.'
}
function Probe-ResidentClose([string]$Stage,[IntPtr]$Child,[uint32]$ChildPid,[switch]$Native) {
    Start-CloseSampler $Child $ChildPid
    $release=if($Native){[ArgusDesktopProbe]::PostNativeClose($hwnd,[uint32]$app.Id)}else{[ArgusDesktopProbe]::ClickMainClose($hwnd,$true)}
    $success=$false;$hideMs=$null;$problem=''
    try {
        $hideMs=Assert-ResidentHide $release $Child $ChildPid
        $success=$true
    } catch {
        $problem=$_.Exception.Message
        Write-Warning "${Stage} retained failure: $problem"
    } finally {
        Report-CloseSampler $Stage $release -RecordOnly
    }
    $telemetry.resident_proof+=[ordered]@{stage=$Stage;passed=$success;hide_ms=$hideMs;nativeSC_CLOSE=[bool]$Native;problem=$problem;mainPid=$app.Id;argusPid=$ChildPid}
    Write-Telemetry
    return $success
}
function Assert-ResidentHide([long]$ReleaseTicks,[IntPtr]$Child,[uint32]$ChildPid) {
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        if ($app.HasExited -or -not (Get-Process -Id $ChildPid -ErrorAction SilentlyContinue)) {
            throw 'Resident X exited the existing main or owned Argus process.'
        }
        if (-not [ArgusDesktopProbe]::IsWindowVisible($hwnd) -and
            -not [ArgusDesktopProbe]::IsWindowVisible($Child) -and
            [ArgusDesktopProbe]::VisibleMttUserTopLevelCount([uint32]$app.Id) -eq 0 -and
            [ArgusDesktopProbe]::VisibleTopLevelCount($ChildPid) -eq 0) {
            $ms=[Math]::Round(([Diagnostics.Stopwatch]::GetTimestamp()-$ReleaseTicks)*1000.0/[Diagnostics.Stopwatch]::Frequency,1)
            if ($ms -gt 500) { throw "Resident X took $ms ms to hide actual windows." }
            return $ms
        }
        Start-Sleep -Milliseconds 15
    } while ($timer.Elapsed.TotalSeconds -lt 8)
    throw 'Resident X did not hide the verified app and child.'
}
function Reopen-Resident([uint32]$ExpectedChildPid) {
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $handoff=Start-Process -FilePath $Candidate -WorkingDirectory (Split-Path $Candidate) -PassThru
    $null=Wait-Until {
        if ($app.HasExited) { throw 'Manual reopen replaced the resident process.' }
        if ([ArgusDesktopProbe]::IsWindowVisible($hwnd) -and [ArgusDesktopProbe]::Responds($hwnd)) { $true }
    } 'same hidden main HWND visibly restored' 6
    $ms=$watch.ElapsedMilliseconds
    if (-not $handoff.WaitForExit(6000) -or $handoff.ExitCode -ne 0) { throw 'Manual reopen did not hand off and exit.' }
    $matches=@(Get-CimInstance Win32_Process -Filter "Name='mtt-file-manager.exe'" | Where-Object { $_.ExecutablePath -eq $Candidate })
    if ($matches.Count -ne 1 -or $matches[0].ProcessId -ne $app.Id) { throw 'Resident reopen created a duplicate installed instance.' }
    if ($ExpectedChildPid -ne [ArgusDesktopProbe]::Pid([ArgusDesktopProbe]::EmbeddedArgus($hwnd))) { throw 'Resident reopen replaced the prepared Argus process.' }
    $ms
}
function Get-ResidentToggle {
    $root=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
    $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,'Always resident')
    foreach ($control in $root.FindAll([Windows.Automation.TreeScope]::Descendants,$condition)) {
        if ($control.Current.ControlType -eq [Windows.Automation.ControlType]::CheckBox -and
            -not $control.Current.IsOffscreen -and $control.Current.IsEnabled) { return $control }
    }
}
function Read-ResidentPreference {
    $python=@'
import os, sqlite3
with sqlite3.connect(os.environ["MTT_ARGUS_TEST_STATE"], timeout=2) as db:
    row=db.execute("SELECT value FROM user_preferences WHERE key='minimize_to_tray'").fetchone()
    print(row[0] if row else 'missing')
'@
    $value=$python | & python.exe '-'
    if ($LASTEXITCODE) { throw 'Could not read resident fixture preference.' }
    return ($value -join '')
}
function Assert-ResidentTaskState([bool]$Enabled) {
    $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $scheduler=New-Object -ComObject 'Schedule.Service'
    $scheduler.Connect()
    $task=$scheduler.GetFolder('\').GetTask('BDExplorer-Resident-'+$sid)
    $def=$task.Definition
    if ($task.Enabled -ne $Enabled -or $def.Actions.Count -ne 1 -or $def.Triggers.Count -ne 1 -or
        $def.Actions.Item(1).Path -ine $Candidate -or $def.Actions.Item(1).Arguments -cne '--resident-startup' -or
        $def.Principal.LogonType -ne 3 -or $def.Principal.RunLevel -ne 1 -or $def.Triggers.Item(1).Type -ne 9) {
        throw "Installed resident registration does not match expected Enabled=$Enabled and exact protected login command."
    }
    $user=$def.Principal.UserId
    if ($user -notmatch '^S-1-') { $user=([Security.Principal.NTAccount]::new($user).Translate([Security.Principal.SecurityIdentifier])).Value }
    if ($user -cne $sid) { throw 'Registered login task is not owned by the exact interactive user.' }
    Write-Host "Verified actual installed current-user resident task Enabled=$Enabled, exact --resident-startup action, SID=$sid"
}
function Open-Argus {
    Click-Name 'New tab' 418 18
    Start-Sleep -Milliseconds 700
    Capture '01-plus-menu'
    # Require the actual menu element, not a fixed coordinate that may
    # change with the number of Explorer tabs. A single human-like click
    # must consume the popup and open the tab.
    Click-Name 'Task Manager' -MeasureRelease
}
$residentProof={
        # Fresh/missing preference is resident ON; older explicitly saved OFF
        # was covered by the earlier true-exit cases. Keep the exact installed
        # executable and independently running Argus positive control.
        Assert-ResidentTaskState $true
        $clearResident=@'
import os,sqlite3
with sqlite3.connect(os.environ["MTT_ARGUS_TEST_STATE"]) as db:
    db.execute("DELETE FROM user_preferences WHERE key='minimize_to_tray'")
'@
        $clearResident | & python.exe '-'
        if ($LASTEXITCODE -or (Read-ResidentPreference) -ne 'missing') { throw 'Could not establish fresh default resident setting.' }
        $app=Start-Process -FilePath $Candidate -ArgumentList @('--open-folder',('"'+$fixture.FullName+'"')) -WorkingDirectory (Split-Path $Candidate) -PassThru
        $hwnd=Wait-Until { [ArgusDesktopProbe]::FindMtt([uint32]$app.Id) } 'default resident visible startup' 55
        $hidden=Wait-Until { [ArgusDesktopProbe]::EmbeddedArgus($hwnd) } 'default resident prepared Argus' 20
        $owned=Get-Process -Id ([ArgusDesktopProbe]::Pid($hidden));$ownedGuid=Get-OwnedArgusGuid $owned.Id
        Ensure-FullyOnscreenResident
        Open-Argus
        $child=Wait-Until { Probe-Child } 'default resident real visible Argus tab' 12
        if ([ArgusDesktopProbe]::Pid($child) -ne $owned.Id) { throw 'Default resident tab started another Argus.' }
        Capture '12-default-resident-before-X'
        Start-CloseSampler $child $owned.Id
        $release=[ArgusDesktopProbe]::ClickMainClose($hwnd,$true)
        $hiddenMs=Assert-ResidentHide $release $child $owned.Id
        Report-CloseSampler 'resident-X-visible-Argus' $release
        Assert-NoOwnedTray 'resident-hidden-X' $ownedGuid
        $null=Wait-Until { [ArgusDesktopProbe]::TrayResult([Guid]'664bb25c-9eef-47ef-9459-15ad93815cd8') -eq 0 } 'resident product tray icon'
        $sameMain=$app.Id;$sameChild=$owned.Id
        $reopenMs=Reopen-Resident $sameChild
        $visible=Wait-Until { Probe-Child } 'same prepared Argus tab visible after resident reopen' 10
        if ([ArgusDesktopProbe]::Pid($visible) -ne $sameChild) { throw 'Resident reopen did not preserve the selected Task Manager.' }
        Ensure-FullyOnscreenResident
        Capture '13-default-resident-same-process-reopen'
        $telemetry.resident_proof+= [ordered]@{stage='missing-preference-default-on'; mainPid=$sameMain; argusPid=$sameChild; mouseReleaseToHide_ms=$hiddenMs; relaunchToVisible_ms=$reopenMs; sameMainAndArgus=$true; noDuplicate=$true}
        Write-Telemetry
        Assert-StationaryClosePointer
        $null=Sample-ActualCloseHover 'after-reopen-before-stationary-second-X'
        if(-not (Probe-ResidentClose 'resident-Argus-stationary-second-X' $visible $sameChild)) {
            throw 'Actual stationary repeated X failed with visible Argus; no cursor-motion/native fallback allowed.'
        }
        Assert-NoOwnedTray 'resident-second-hidden-X' $ownedGuid
        Invoke-ExactMttTrayExit
        if (-not $app.WaitForExit(12000) -or -not $owned.WaitForExit(10000)) { throw 'Explicit resident tray Exit did not terminate main and owned Argus.' }
        Verify-TrayWithControl 'resident-explicit-tray-exit' $ownedGuid $externalFixture.Guid
        $telemetry.resident_proof+= [ordered]@{stage='resident-tray-exit'; mainExited=$true; ownedArgusExited=$true; externalArgusAlive=(-not $externalFixture.Process.HasExited)}
        Write-Telemetry
        Assert-ResidentTaskState $true

        Write-Host 'PASS actual selected-Argus stationary resident X; same-instance reopen; same-coordinate second X; explicit tray Exit.'
}
$residentStartupProof={
        Assert-ResidentTaskState $true
        $clearResident=@'
import os,sqlite3
with sqlite3.connect(os.environ["MTT_ARGUS_TEST_STATE"]) as db:
    db.execute("DELETE FROM user_preferences WHERE key='minimize_to_tray'")
'@
        $clearResident | & python.exe '-'
        if ($LASTEXITCODE -or (Read-ResidentPreference) -ne 'missing') { throw 'Could not establish missing resident preference for hidden launch.' }
        # Invoke the installed scheduler's exact command line as a real process.
        # This tests runtime logon behavior, not a simulated Windows logon event.
        $app=Start-Process -FilePath $Candidate -ArgumentList '--resident-startup' -WorkingDirectory (Split-Path $Candidate) -PassThru
        $watch=[Diagnostics.Stopwatch]::StartNew();$hwnd=[IntPtr]::Zero;$hidden=[IntPtr]::Zero;$samples=0
        do {
            if ($app.HasExited) { throw 'Protected resident-startup command unexpectedly exited.' }
            $samples++
            if ([ArgusDesktopProbe]::VisibleMttUserTopLevelCount([uint32]$app.Id) -ne 0 -or
                [ArgusDesktopProbe]::Pid([ArgusDesktopProbe]::GetForegroundWindow()) -eq $app.Id) {
                throw 'Logon startup exposed a window or stole keyboard focus.'
            }
            $hwnd=[ArgusDesktopProbe]::FindMttAny([uint32]$app.Id)
            if ($hwnd -ne [IntPtr]::Zero) {
                if ([ArgusDesktopProbe]::IsWindowVisible($hwnd)) {
                    throw 'Logon startup set the actual root HWND visible, even if visually cloaked.'
                }
                $hidden=[ArgusDesktopProbe]::EmbeddedArgus($hwnd)
            }
            if ($hidden -ne [IntPtr]::Zero) { break }
            Start-Sleep -Milliseconds 25
        } while ($watch.Elapsed.TotalSeconds -lt 65)
        if ($hidden -eq [IntPtr]::Zero) { throw 'Hidden logon startup did not prepare a real embedded Argus HWND.' }
        $owned=Get-Process -Id ([ArgusDesktopProbe]::Pid($hidden));$ownedGuid=Get-OwnedArgusGuid $owned.Id
        if ([ArgusDesktopProbe]::IsWindowVisible($hwnd) -or [ArgusDesktopProbe]::IsWindowVisible($hidden) -or
            [ArgusDesktopProbe]::VisibleTopLevelCount([uint32]$owned.Id) -ne 0) { throw 'Prepared hidden logon app exposed its window.' }
        if(-not [ArgusDesktopProbe]::InitialVisibilityHold($hwnd)) {
            throw 'Prepared hidden installed startup lacks the exact native initial visibility hold.'
        }
        $preparedMs=$watch.ElapsedMilliseconds
        # The real toolkit has already rendered its startup frame by this
        # stage; sample another 1 s so a delayed first show cannot escape.
        $settle=[Diagnostics.Stopwatch]::StartNew()
        while($settle.ElapsedMilliseconds -lt 1000) {
            $samples++
            $fgPid=[ArgusDesktopProbe]::Pid([ArgusDesktopProbe]::GetForegroundWindow())
            if($app.HasExited -or $owned.HasExited -or [ArgusDesktopProbe]::IsWindowVisible($hwnd) -or
               [ArgusDesktopProbe]::IsWindowVisible($hidden) -or
               [ArgusDesktopProbe]::VisibleMttUserTopLevelCount([uint32]$app.Id) -ne 0 -or
               [ArgusDesktopProbe]::VisibleTopLevelCount([uint32]$owned.Id) -ne 0 -or
               $fgPid -eq $app.Id -or $fgPid -eq $owned.Id -or
               -not [ArgusDesktopProbe]::InitialVisibilityHold($hwnd)) {
                throw 'Prepared hidden startup exposed/activated a surface or lost its hold before genuine restore.'
            }
            Start-Sleep -Milliseconds 25
        }
        Assert-NoOwnedTray 'logon-hidden-prewarm' $ownedGuid
        Capture-ActualDesktop '14a-real-hidden-logon-prewarm'
        $telemetry.resident_proof+= [ordered]@{stage='real-installed-resident-startup-command'; mainPid=$app.Id; argusPid=$owned.Id; startupToPrepared_ms=$preparedMs; samples=$samples; visibleOrForegroundSamples=0; exactInitialVisibilityHold=$true; sampling='observed at approximately 25 ms through an extra 1 s prepared settle, not an actual Windows sign-out/sign-in'}
        Write-Telemetry
        $reopenMs=Reopen-Resident $owned.Id
        $null=Wait-Until { -not [ArgusDesktopProbe]::InitialVisibilityHold($hwnd) } 'genuine native application restore released exact initial visibility hold' 4
        Ensure-FullyOnscreenResident
        Capture '14-logon-resident-manual-reopen'
        $telemetry.resident_proof+= [ordered]@{stage='logon-resident-reopen'; relaunchToVisible_ms=$reopenMs; sameMainAndArgus=$true; noDuplicate=$true; initialVisibilityHoldRemoved=$true}
        Write-Telemetry

        if (Probe-Child) { throw 'Hidden startup should reopen the actual Explorer, not select a native Argus tab.' }
        Assert-ActualCloseHoverAfterClientMotion
        if (-not (Probe-ResidentClose 'resident-Explorer-first-X-after-client-motion' $hidden $owned.Id)) {
            throw 'Explorer-only resident close failed after actual client motion.'
        }
        $sameMain=$app.Id;$sameChild=$owned.Id
        $ms=Reopen-Resident $sameChild
        Ensure-FullyOnscreenResident
        if (Probe-Child) { throw 'Reopening Explorer unexpectedly selected hidden Argus.' }
        Assert-StationaryClosePointer
        if(-not (Probe-ResidentClose 'resident-Explorer-stationary-second-X' $hidden $sameChild)) {
            throw 'Explorer-only actual stationary repeated X failed.'
        }
        $telemetry.resident_proof+=[ordered]@{stage='Explorer-stationary-X-reopen';sameMainAndArgus=$true;noDuplicate=$true;firstReopen_ms=$ms;mainPid=$sameMain;argusPid=$sameChild}
        Write-Telemetry
        $null=Reopen-Resident $sameChild
        Ensure-FullyOnscreenResident
        # Toggle OFF through the actual accessible settings control; do not
        # inject a preference or task-registration event for this case.
        [Windows.Forms.SendKeys]::SendWait('^,')
        $null=Wait-Until { Find-Name 'Search settings' } 'actual settings search field' 8
        Click-Name 'Search settings'
        [Windows.Forms.SendKeys]::SendWait('Always resident')
        Start-Sleep -Milliseconds 800
        [Windows.Forms.SendKeys]::SendWait('{ENTER}')
        $toggle=Wait-Until { Get-ResidentToggle } 'visible Always resident checkbox after actual settings search' 10
        $r=$toggle.Current.BoundingRectangle;$frame=Rect $hwnd
        Capture '15-resident-setting-on'
        Click-Client ([int]($r.Left+$r.Width/2-$frame.L)) ([int]($r.Top+$r.Height/2-$frame.T))
        $null=Wait-Until { (Read-ResidentPreference) -eq 'false' -and (Get-ResidentToggle) } 'actual OFF preference persisted after task operation' 30
        Assert-ResidentTaskState $false
        Capture '16-resident-setting-off'
        [Windows.Forms.SendKeys]::SendWait('{ESC}')
        $null=Wait-Until { -not (Find-Name 'Search settings') } 'settings dismissed before true X' 8
        Ensure-FullyOnscreenResident
        $release=[ArgusDesktopProbe]::ClickMainClose($hwnd,$true)
        Observe-Close 'resident-toggle-off-actual-main-X' $release $hidden $owned.Id
        if (-not $owned.WaitForExit(10000)) { throw 'Actual OFF X left the owned Argus running.' }
        Verify-TrayWithControl 'resident-toggle-off-exit' $ownedGuid $externalFixture.Guid
        $telemetry.resident_proof+= [ordered]@{stage='actual-settings-off-and-X'; savedPreference='false'; mainExited=$true; ownedArgusExited=$true; externalArgusAlive=(-not $externalFixture.Process.HasExited)}
        Write-Telemetry
        Write-Host 'PASS hidden installed startup; Explorer-only actual stationary repeated X and client hover; actual settings OFF exits both owned processes.'
}
$workspaceResetProof={
    . (Join-Path $PSScriptRoot 'workspace-reopen-pixels.ps1')
    $start=New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'BD-Workspace-Start') -Force
    $work=New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'BD-Workspace-Work') -Force
    $startupMarker='startup-workspace-marker.txt';$workMarker='old-workspace-marker.txt'
    Set-Content -LiteralPath (Join-Path $start.FullName $startupMarker) -Value 'startup marker'
    Set-Content -LiteralPath (Join-Path $work.FullName $workMarker) -Value 'working marker'
    foreach ($i in 1..5) {
        $name='old-workspace-marker-{0:D2}-XXXXXXXXXXXXXXXX.txt' -f $i
        Set-Content -LiteralPath (Join-Path $work.FullName $name) -Value 'synthetic old-only visible row'
    }
    $copySource=New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'BD-Workspace-Copy-Source') -Force
    $copyFrom=Join-Path $copySource.FullName 'workspace-conflict.txt'
    $copyTo=Join-Path $work.FullName 'workspace-conflict.txt'
    Set-Content -LiteralPath $copyFrom -Value 'synthetic source; must remain'
    Set-Content -LiteralPath $copyTo -Value 'synthetic destination; must remain'
    $fromHash=(Get-FileHash -LiteralPath $copyFrom).Hash
    $toHash=(Get-FileHash -LiteralPath $copyTo).Hash
    $env:BD_WORKSPACE_START=$start.FullName
    $env:BD_WORKSPACE_SAVED=Join-Path $fixture.FullName 'old-workspace.json'
    @'
import os,sqlite3
with sqlite3.connect(os.environ["MTT_ARGUS_TEST_STATE"]) as db:
    db.execute("DELETE FROM user_preferences WHERE key='remember_last_workspace'")
    db.executemany("INSERT OR REPLACE INTO user_preferences VALUES (?,?)",[
        ("minimize_to_tray","true"),("startup_location","custom"),
        ("startup_custom_path",os.environ["BD_WORKSPACE_START"]),("activate_new_tabs","true"),
        ("native_copy_engine","true"),("auto_dismiss_successful_transfers","true"),
        ("view_mode_normal","list")])
'@ | & python.exe '-'
    if ($LASTEXITCODE) { throw 'Could not seed isolated workspace fixture.' }

    function Read-WorkspacePreference {
        $value=@'
import os,sqlite3
with sqlite3.connect(os.environ["MTT_ARGUS_TEST_STATE"],timeout=2) as db:
    row=db.execute("SELECT value FROM user_preferences WHERE key='remember_last_workspace'").fetchone()
    print(row[0] if row else 'missing')
'@ | & python.exe '-'
        if ($LASTEXITCODE) { throw 'Could not read actual workspace preference.' }
        $value -join ''
    }
    function Get-WorkspaceToggle {
        $toggle=Find-Name 'Keep last workspace'
        if ($toggle -and $toggle.Current.IsEnabled -and
            $toggle.Current.ControlType -eq [Windows.Automation.ControlType]::CheckBox) { $toggle }
        else {
            $root=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
            $match=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,'Keep last workspace')
            $root.FindAll([Windows.Automation.TreeScope]::Descendants,$match) | Where-Object {
                $_.Current.IsEnabled -and -not $_.Current.IsOffscreen -and
                $_.Current.ControlType -eq [Windows.Automation.ControlType]::CheckBox
            } | Select-Object -First 1
        }
    }
    function Set-WorkspacePreference([string]$Value) {
        Ensure-Foreground
        [Windows.Forms.SendKeys]::SendWait('^,')
        $null=Wait-Until { Find-Name 'Search settings' } 'real settings search' 8
        Click-Name 'Search settings'
        [Windows.Forms.SendKeys]::SendWait('Keep last workspace')
        Start-Sleep -Milliseconds 750
        [Windows.Forms.SendKeys]::SendWait('{ENTER}')
        $toggle=Wait-Until { Get-WorkspaceToggle } 'visible workspace checkbox after settings search' 10
        Capture "workspace-setting-before-$Value"
        $b=$toggle.Current.BoundingRectangle;$f=Rect $hwnd
        Click-Client ([int]($b.Left+$b.Width/2-$f.L)) ([int]($b.Top+$b.Height/2-$f.T))
        $null=Wait-Until { (Read-WorkspacePreference) -ceq $Value } "actual checkbox saved $Value" 12
        Capture "workspace-setting-after-$Value"
        [Windows.Forms.SendKeys]::SendWait('{ESC}')
        $null=Wait-Until { -not (Find-Name 'Search settings') } 'settings dismissed before actual X' 8
    }
    function Open-WorkFolder {
        $handoff=Start-Process -FilePath $Candidate -ArgumentList @('--open-folder',('"{0}"' -f $work.FullName)) -WorkingDirectory (Split-Path $Candidate) -PassThru
        if (-not $handoff.WaitForExit(6000) -or $handoff.ExitCode -ne 0) { throw 'Shell folder activation failed to hand off.' }
        $null=Wait-Until { @(Explorer-Closes).Count -eq 2 -and (Find-Name $workMarker) } 'two actual tabs and visible working folder marker' 15
        Ensure-Foreground
    }
    function Open-WorkingSearch {
        $mode=Wait-Until { Find-Name 'Name search (includes subfolders). Click to search text contents.' } 'visible recursive search mode' 12
        $r=$mode.Current.BoundingRectangle;$f=Rect $hwnd
        Click-Client ([int]($r.Left-100-$f.L)) ([int]($r.Top+$r.Height/2-$f.T))
        Start-Sleep -Milliseconds 250
        [Windows.Forms.SendKeys]::SendWait('^a')
        Start-Sleep -Milliseconds 250
        [Windows.Forms.Clipboard]::SetText('old-workspace-marker')
        [Windows.Forms.SendKeys]::SendWait('^v')
        $null=Wait-Until { (Find-Name "Search results in $($work.Name)") -and (Find-Name $workMarker) } 'actual search result in the working tab before X' 15
        Capture 'workspace-off-working-search'
    }
    function Hide-WorkspaceWindow {
        Ensure-Foreground
        $release=[ArgusDesktopProbe]::ClickMainClose($hwnd,$true)
        $null=Assert-ResidentHide $release $hidden $owned.Id
        if($env:MTT_RESIDENT_OWNER_CLOAK_FIXTURE -eq '1' -and (Read-WorkspacePreference) -ceq 'false'){
            Start-Sleep -Milliseconds 850
            if([ArgusDesktopProbe]::IsWindowVisible($hwnd)){throw 'Workspace reset OFF negative control unexpectedly became native-visible after X.'}
        }
    }
    function Sample-FreshWorkspaceReopen([string]$Stage,[string]$StartupReference,$StartupClient,$StartupMarkerBounds) {
        Ensure-Foreground
        $old=Wait-Until { Find-Name $workMarker } 'visible prior workspace marker, for actual pixel control' 10
        $oldBounds=$old.Current.BoundingRectangle
        $oldClient=[ArgusDesktopProbe]::ClientScreenRect($hwnd)
        if ($oldClient.L -ne $StartupClient.L -or $oldClient.T -ne $StartupClient.T -or
            $oldClient.Rt -ne $StartupClient.Rt -or $oldClient.B -ne $StartupClient.B) {
            throw 'Workspace actual reference client moved or resized.'
        }
        # File name rows, not title/tab/toolbar or arbitrary window brightness.
        # Actual UIA marker coordinates ground the discriminating pixel region.
        $left=[int]([Math]::Min($oldBounds.Left,$StartupMarkerBounds.Left)-$oldClient.L)
        $top=[int]([Math]::Min($oldBounds.Top,$StartupMarkerBounds.Top)-$oldClient.T)
        $right=[Math]::Min($oldClient.Rt-$oldClient.L-4,$left+320)
        $bottom=[Math]::Min($oldClient.B-$oldClient.T-40,[int]($top+220*[ArgusDesktopProbe]::GetDpiForWindow($hwnd)/96))
        $oldReference=Join-Path $shots "$Stage-before-X.png"
        [WorkspaceReopenPixels]::SaveReference($hwnd,$oldReference)
        $sampler=[WorkspaceReopenPixels]::Start($hwnd,[uint32]$app.Id,$shots,$Stage,$oldReference,$StartupReference,$left,$top,$right,$bottom)
        try {
            Hide-WorkspaceWindow
            $sampler.MarkHidden()
            $null=Reopen-Resident $owned.Id
            Start-Sleep -Milliseconds 750
            Assert-FreshWorkspace $Stage
            $result=$sampler.Finish()
            $telemetry.workspace_reset_proof+= [ordered]@{stage="$Stage-actual-early-pixels";firstAuthentic=$result.FirstAuthentic;firstAuthenticMs=$result.FirstAuthenticMs;firstNativeVisibleMs=$result.FirstVisibleMs;preVisibleGapMs=$result.PreVisibleGapMs;oldFrames=$result.OldFrames;newFrames=$result.NewFrames;unidentifiedFrames=$result.UnidentifiedFrames;visibleFrames=$result.VisibleFrames;maxSampleGapMs=$result.MaximumVisibleGapMs;oldWitnesses=$result.OldWitnesses;newWitnesses=$result.NewWitnesses;samples=$result.Samples;note='First identifiable actual file-list frame at measured GDI desktop sample intervals. No assertion about sub-sampling or unidentified frames.'}
            Write-Telemetry
            if ($result.FirstAuthentic -cne 'new' -or $result.OldFrames -ne 0 -or
                $result.NewFrames -lt 3 -or $result.MaximumVisibleGapMs -gt 100 -or
                $result.PreVisibleGapMs -lt 0 -or $result.PreVisibleGapMs -gt 100 -or
                $result.FirstAuthenticMs-$result.FirstVisibleMs -gt 180) {
                throw "Actual early workspace pixels were stale or evidence insufficient: $($result.FirstAuthentic), old $($result.OldFrames), new $($result.NewFrames), gap $($result.MaximumVisibleGapMs) ms."
            }
        } finally { $sampler.Dispose() }
    }
    function Assert-FreshWorkspace([string]$Stage) {
        $null=Wait-Until {
            @(Explorer-Closes).Count -eq 1 -and (Find-Name $startupMarker) -and
                -not (Find-Name $workMarker) -and -not (Find-Name "Search results in $($work.Name)")
        } 'fresh startup location, one Explorer tab, no working marker or search view' 15
        Ensure-Foreground
        Capture $Stage
        $telemetry.workspace_reset_proof+= [ordered]@{stage=$Stage;mainPid=$app.Id;hwnd=$hwnd.ToInt64();workspaceTabs=1;startupMarker=$true;oldWorkMarker=$false}
        Write-Telemetry
    }

    $app=Start-Process -FilePath $Candidate -WorkingDirectory (Split-Path $Candidate) -PassThru
    $hwnd=Wait-Until { [ArgusDesktopProbe]::FindMtt([uint32]$app.Id) } 'visible configured startup window' 55
    $hidden=Wait-Until { [ArgusDesktopProbe]::EmbeddedArgus($hwnd) } 'owned prewarmed Argus' 20
    $owned=Get-Process -Id ([ArgusDesktopProbe]::Pid($hidden))
    Ensure-FullyOnscreenResident
    if ((Read-WorkspacePreference) -cne 'missing') { throw 'Legacy default fixture unexpectedly has a workspace setting.' }
    $startElement=Wait-Until { Find-Name $startupMarker } 'configured startup marker in the real Explorer list' 15
    $startupBounds=$startElement.Current.BoundingRectangle
    $startupClient=[ArgusDesktopProbe]::ClientScreenRect($hwnd)
    $startupReference=Join-Path $shots 'workspace-startup-reference.png'
    [WorkspaceReopenPixels]::SaveReference($hwnd,$startupReference)
    Open-WorkFolder
    Hide-WorkspaceWindow
    $null=Reopen-Resident $owned.Id
    $null=Wait-Until { @(Explorer-Closes).Count -eq 2 -and (Find-Name $workMarker) } 'missing preference preserves actual workspace' 15
    @'
import os,sqlite3
from pathlib import Path
with sqlite3.connect(os.environ["MTT_ARGUS_TEST_STATE"],timeout=2) as db:
    row=db.execute("SELECT value FROM user_preferences WHERE key='tab_session'").fetchone()
    assert row and 'BD-Workspace-Work' in row[0], "Missing actual legacy work session"
    Path(os.environ["BD_WORKSPACE_SAVED"]).write_text(row[0],encoding="utf-8")
'@ | & python.exe '-'
    if ($LASTEXITCODE) { throw 'Could not capture the actual saved multi-tab workspace.' }
    Ensure-Foreground
    Capture 'workspace-default-on-two-tabs'
    $telemetry.workspace_reset_proof+= [ordered]@{stage='legacy-default-on';mainPid=$app.Id;hwnd=$hwnd.ToInt64();workspaceTabs=2;oldWorkMarker=$true}
    Write-Telemetry

    Set-WorkspacePreference 'false'
    foreach ($pass in 1..2) {
        Sample-FreshWorkspaceReopen "workspace-off-reopen-$pass" $startupReference $startupClient $startupBounds
        if ($pass -eq 1) { Open-WorkFolder; Open-WorkingSearch }
    }

    # An actual application-owned conflict is safely deterministic and has
    # no native modal window blocking the main X. The separate ConflictSetup
    # scope continues checking the installed Windows Shell engine.
    Open-WorkFolder
    $null=Wait-Until { Find-Name 'workspace-conflict.txt' } 'actual destination listing contains conflict fixture' 10
    Click-Client 500 450
    $sources=[Collections.Specialized.StringCollection]::new();$null=$sources.Add($copyFrom)
    $data=[Windows.Forms.DataObject]::new();$data.SetFileDropList($sources)
    $data.SetData('Preferred DropEffect',[IO.MemoryStream]::new([BitConverter]::GetBytes([int]1)))
    [Windows.Forms.Clipboard]::SetDataObject($data,$true)
    $seen=@([Windows.Forms.Clipboard]::GetFileDropList())
    if ($seen.Count -ne 1 -or $seen[0] -ine $copyFrom -or [ArgusDesktopProbe]::GetForegroundWindow() -ne $hwnd) {
        throw 'Refusing paste outside the exact synthetic fixture and its verified window.'
    }
    [ArgusDesktopProbe]::HeldCtrlPaste()
    $null=Wait-Until { Find-Name 'A file already exists at the destination. How do you want to continue?' } 'actual app-owned conflict question' 20
    $null=Wait-Until { Find-Name 'Skip' } 'actual app-owned conflict control' 15
    Capture 'workspace-off-active-conflict-before-X'
    Hide-WorkspaceWindow
    $null=Reopen-Resident $owned.Id
    $null=Wait-Until {
        @(Explorer-Closes).Count -eq 2 -and (Find-Name 'Skip') -and
        (Find-Name 'A file already exists at the destination. How do you want to continue?')
    } 'OFF preserves both working tabs and live decision during actual X/reopen' 15
    Ensure-Foreground
    Capture 'workspace-off-active-conflict-after-reopen'
    Click-Name 'Skip'
    $null=Wait-Until { -not (Find-Name 'Skip') } 'resolved real application-owned conflict' 12
    Start-Sleep -Milliseconds 1200
    if ((Get-FileHash -LiteralPath $copyFrom).Hash -ne $fromHash -or (Get-FileHash -LiteralPath $copyTo).Hash -ne $toHash) {
        throw 'Synthetic copy source or destination changed despite the verified Skip.'
    }
    $telemetry.workspace_reset_proof+= [ordered]@{stage='workspace-off-active-conflict';actualAppOwnedConflict=$true;sameMainAndArgus=$true;workTabsPreserved=$true;decisionPreserved=$true;sourceUnchanged=$true;destinationUnchanged=$true}
    Write-Telemetry
    Hide-WorkspaceWindow
    $null=Reopen-Resident $owned.Id
    Assert-FreshWorkspace 'workspace-off-after-conflict-resolved'

    # An explicit task-manager command still takes its own route after X.
    Hide-WorkspaceWindow
    $handoff=Start-Process -FilePath $Candidate -ArgumentList '--task-manager' -WorkingDirectory (Split-Path $Candidate) -PassThru
    if (-not $handoff.WaitForExit(6000) -or $handoff.ExitCode -ne 0) { throw 'Task Manager did not hand off.' }
    $child=Wait-Until { Probe-Child } 'explicit Task Manager reveals real embedded child' 12
    if ([ArgusDesktopProbe]::Pid($child) -ne $owned.Id) { throw 'Task Manager shortcut replaced the owned child.' }
    Capture 'workspace-off-task-manager-shortcut'
    Hide-WorkspaceWindow
    Invoke-ExactMttTrayExit
    if (-not $app.WaitForExit(12000) -or -not $owned.WaitForExit(10000)) { throw 'Workspace fixture did not exit normally.' }

    # Prove cold startup bypasses a real stale snapshot even if the selected
    # startup policy is still Continue previous session.
    @'
import os,sqlite3
from pathlib import Path
with sqlite3.connect(os.environ["MTT_ARGUS_TEST_STATE"]) as db:
    db.executemany("INSERT OR REPLACE INTO user_preferences VALUES (?,?)",[
        ("startup_location","previous_session"),
        ("tab_session",Path(os.environ["BD_WORKSPACE_SAVED"]).read_text(encoding="utf-8"))])
'@ | & python.exe '-'
    if ($LASTEXITCODE) { throw 'Could not restore isolated stale-session fixture.' }
    $app=Start-Process -FilePath $Candidate -WorkingDirectory (Split-Path $Candidate) -PassThru
    $hwnd=Wait-Until { [ArgusDesktopProbe]::FindMtt([uint32]$app.Id) } 'new cold application HWND' 55
    $hidden=Wait-Until { [ArgusDesktopProbe]::EmbeddedArgus($hwnd) } 'cold owned Argus' 20
    $owned=Get-Process -Id ([ArgusDesktopProbe]::Pid($hidden))
    Ensure-FullyOnscreenResident
    $null=Wait-Until {
        @(Explorer-Closes).Count -eq 1 -and (Find-Name 'This PC') -and
            -not (Find-Name $workMarker) -and -not (Find-Name $startupMarker)
    } 'cold OFF ignores the actual saved old workspace, opens This PC' 15
    if ((Read-WorkspacePreference) -cne 'false') { throw 'The OFF selection did not survive a full exit.' }
    Capture 'workspace-off-cold-this-pc'
    $telemetry.workspace_reset_proof+= [ordered]@{stage='cold-off';mainPid=$app.Id;hwnd=$hwnd.ToInt64();workspaceTabs=1;thisPC=$true;oldWorkMarker=$false}
    Set-WorkspacePreference 'true'
    Hide-WorkspaceWindow
    Invoke-ExactMttTrayExit
    if (-not $app.WaitForExit(12000) -or -not $owned.WaitForExit(10000)) { throw 'Final fixture exit failed.' }
    Write-Telemetry
    Write-Host 'PASS actual default ON, settings OFF and two resident X/open cycles, Task Manager route, true exit and cold OFF with stale workspace, settings ON again.'
}
if ($ProofScope -in @('ResidentOnly','ResidentStartupOnly','ConflictSetup','WorkspaceResetOnly')) {
    if ($Mode -ne 'installed' -or -not $BaselineCandidate -or
        (Get-FileHash -LiteralPath $BaselineCandidate -Algorithm SHA256).Hash -ne $telemetry.binarySha256) {
        throw 'Focused proof requires exact installed release and identical unbundled candidate.'
    }
    $app=$null; $hwnd=[IntPtr]::Zero; $externalFixture=$null
    try {
        if ($ProofScope -in @('ResidentOnly','ResidentStartupOnly')) {
            Write-Host 'Focused resident runtime proof: no prior close, search or copy-conflict fixture.'
            $externalFixture=Start-ExternalArgusFixture
            $externalWindow=Wait-Until { [ArgusDesktopProbe]::VisibleStandaloneArgus([uint32]$externalFixture.Process.Id) } 'independent Argus control visible'
            [ArgusDesktopProbe]::ShowWindowAsync($externalWindow,0) | Out-Null
            if ($ProofScope -eq 'ResidentOnly') { . $residentProof } else { . $residentStartupProof }
        } elseif ($ProofScope -eq 'WorkspaceResetOnly') {
            . $workspaceResetProof
        } else {
            # Independent setup-only check. Synthetic files; physical held
            # Ctrl+V instead of a microsecond SendKeys pulse, and exact CF_HDROP.
            Write-Host 'Independent synthetic copy-conflict setup only; does not gate resident proof.'
            $source=New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'conflict-source') -Force
            $dest=New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'conflict-destination') -Force
            $from=Join-Path $source.FullName 'same-name.txt';$to=Join-Path $dest.FullName 'same-name.txt'
            Set-Content -LiteralPath $from -Value 'synthetic source';Set-Content -LiteralPath $to -Value 'synthetic destination'
            $fromHash=(Get-FileHash -LiteralPath $from).Hash;$toHash=(Get-FileHash -LiteralPath $to).Hash
            $app=Start-Process -FilePath $Candidate -ArgumentList @('--open-folder',('"'+$dest.FullName+'"')) -WorkingDirectory (Split-Path $Candidate) -PassThru
            $hwnd=Wait-Until { $h=[ArgusDesktopProbe]::FindMtt([uint32]$app.Id);if($h -and [ArgusDesktopProbe]::Responds($h)){$h} } 'focused copy setup actual main visible' 55
            Ensure-Foreground
            $null=Wait-Until { Find-Name 'same-name.txt' } 'actual destination listing contains same-name fixture' 12
            $null=Wait-Until { Find-Name $dest.Name } 'actual destination tab/breadcrumb' 12
            Capture 'conflict-setup-before-physical-paste'
            Click-Client 500 450
            $sources=[Collections.Specialized.StringCollection]::new();$null=$sources.Add($from)
            $data=[Windows.Forms.DataObject]::new();$data.SetFileDropList($sources)
            $data.SetData('Preferred DropEffect',[IO.MemoryStream]::new([BitConverter]::GetBytes([int]1)))
            [Windows.Forms.Clipboard]::SetDataObject($data,$true)
            $seen=@([Windows.Forms.Clipboard]::GetFileDropList())
            if ($seen.Count -ne 1 -or $seen[0] -ine $from) { throw 'Exact fixture CF_HDROP readback failed.' }
            $readback=[Windows.Forms.Clipboard]::GetDataObject()
            $effect=$readback.GetData('Preferred DropEffect')
            $effectBytes=if($effect -is [IO.MemoryStream]){$effect.ToArray()}elseif($effect -is [byte[]]){$effect}else{throw 'Unrecognized clipboard drop-effect representation.'}
            if ($effectBytes.Count -lt 4 -or [BitConverter]::ToInt32([byte[]]$effectBytes,0) -ne 1) {
                throw 'Verified CF_HDROP must request copy, not move.'
            }
            if ((Get-FileHash -LiteralPath $seen[0]).Hash -ne $fromHash -or (Get-FileHash -LiteralPath $to).Hash -ne $toHash) {
                throw 'Source/destination hashes changed before paste.'
            }
            $telemetry.native_conflict_fixture=[ordered]@{source=$from;destination=$to;clipboardReadback=$seen;copyEffect=1;sourceSha256=$fromHash;destinationSha256=$toHash}
            Write-Telemetry
            if ([ArgusDesktopProbe]::GetForegroundWindow() -ne $hwnd -or [ArgusDesktopProbe]::Pid($hwnd) -ne $app.Id) {
                throw 'Refusing physical paste outside verified MTT.'
            }
            $script:conflictBaselineHandles=@([ArgusDesktopProbe]::NativeTopLevelHandles())
            if ($script:conflictBaselineHandles.Count -eq 0 -or -not ($script:conflictBaselineHandles -contains $hwnd)) {
                throw 'Could not capture the actual pre-paste native top-level baseline.'
            }
            $telemetry.native_conflict_fixture.prePasteHwndBaseline=@($script:conflictBaselineHandles|ForEach-Object{$_.ToInt64()})
            $telemetry.native_conflict_fixture.prePasteRoot=$hwnd.ToInt64()
            $telemetry.native_conflict_fixture.prePasteRootPid=$app.Id
            Write-Telemetry
            [ArgusDesktopProbe]::HeldCtrlPaste()
            # The native prompt may be owned or newly created unowned in the
            # exact same app process. Both require live fixture-specific UIA
            # identity and the actual current hit target, never coordinates.
            $skip=Wait-Until { Find-NativeConflictSkip } 'actual native prompt with verified root relationship, exact fixture and enabled Skip' 20
            Capture-ActualDesktop 'conflict-setup-actual-prompt'
            if ((Get-FileHash -LiteralPath $from).Hash -ne $fromHash -or (Get-FileHash -LiteralPath $to).Hash -ne $toHash) {
                throw 'Synthetic files changed before the conflict decision.'
            }
            $sx=$skip.X;$sy=$skip.Y;$dialog=$skip.Dialog;$dialogPid=$skip.DialogPid
            if (-not [ArgusDesktopProbe]::SetCursorPos($sx,$sy)) { throw 'Could not place physical cursor on verified Skip.' }
            Start-Sleep -Milliseconds 150
            $point=New-Object 'ArgusDesktopProbe+P'
            if (-not [ArgusDesktopProbe]::GetCursorPos([ref]$point) -or $point.X -ne $sx -or $point.Y -ne $sy) {
                throw 'Native Skip cursor did not reach exact visible control.'
            }
            # Revalidate ownership, visible fixture labels, current UIA
            # rectangle and actual native hit immediately before click.
            $checked=Find-NativeConflictSkip
            $hit=[ArgusDesktopProbe]::At($sx,$sy)
            if (-not $checked -or $checked.Dialog -ne $dialog -or $checked.DialogPid -ne $dialogPid -or
                $checked.X -ne $sx -or $checked.Y -ne $sy -or
                [ArgusDesktopProbe]::GetForegroundWindow() -ne $dialog -or
                [ArgusDesktopProbe]::GetAncestor($hit,2) -ne $dialog -or
                [ArgusDesktopProbe]::Pid($hit) -ne $dialogPid) {
                throw 'Refusing click: exact owned native prompt or UIA target changed.'
            }
            $telemetry.native_conflict_observation=$checked.Evidence
            Write-Telemetry
            Write-Host "Verified native conflict Skip HWND=$($dialog.ToInt64()) dialog PID=$dialogPid app PID=$($app.Id), root owner=$($checked.Evidence.rootOwner), cursor=$sx,$sy"
            [ArgusDesktopProbe]::Click($sx,$sy)
            $null=Wait-Until { -not [ArgusDesktopProbe]::IsWindowVisible($dialog) } 'actual native conflict consumed Skip' 8
            Start-Sleep -Milliseconds 1200
            $afterFrom=(Get-FileHash -LiteralPath $from).Hash;$afterTo=(Get-FileHash -LiteralPath $to).Hash
            if ($afterFrom -ne $fromHash -or $afterTo -ne $toHash) { throw 'Synthetic files changed during skipped conflict.' }
            Ensure-Foreground
            $null=Wait-Until { Find-Name 'same-name.txt' } 'unchanged actual destination row after Skip' 8
            Capture-ActualDesktop 'conflict-setup-after-verified-skip'
            $telemetry.file_operation_close_proof+= [ordered]@{input='setup-only-held-native-paste';actualConflictVisible=$true;resolvedWith='Skip';sourceUnchanged=$true;destinationUnchanged=$true;sourceSha256After=$afterFrom;destinationSha256After=$afterTo;appPid=$app.Id;dialogPid=$dialogPid;authorization=$checked.Evidence.authorization;closeDuringConflictNotTested=$true}
            Write-Telemetry
            Write-Host 'PASS actual same-name copy conflict created from verified held physical Ctrl+V, Skip preserved both synthetic files. Close-during-conflict is not claimed by this setup-only check.'
        }
    } catch {
        # Save actual screen even when foreground unexpectedly changes; this
        # is a disposable CI desktop, not a live user desktop.
        try {
            $screen=[Windows.Forms.Screen]::PrimaryScreen.Bounds
            $bm=[Drawing.Bitmap]::new($screen.Width,$screen.Height)
            try { $g=[Drawing.Graphics]::FromImage($bm);try{$g.CopyFromScreen($screen.Left,$screen.Top,0,0,$bm.Size)}finally{$g.Dispose()};$bm.Save((Join-Path $shots 'focused-proof-failed-screen.png'),[Drawing.Imaging.ImageFormat]::Png) } finally { $bm.Dispose() }
            $fg=[ArgusDesktopProbe]::GetForegroundWindow(); Write-Host "Failure foreground HWND=$($fg.ToInt64()) PID=$([ArgusDesktopProbe]::Pid($fg)) verified MTT HWND=$($hwnd.ToInt64())"
            if($ProofScope -eq 'ConflictSetup' -and $script:conflictCandidateEvidence){
                $telemetry.native_conflict_rejected_observation=$script:conflictCandidateEvidence
                Write-Host ($script:conflictCandidateEvidence | ConvertTo-Json -Depth 8 -Compress)
            }
        } catch { Write-Warning "Could not capture focused proof failure: $_" }
        Write-Telemetry
        throw
    } finally {
        if ($script:closeSampler) { $script:closeSampler.Dispose();$script:closeSampler=$null }
        if ($app -and -not $app.HasExited) { $null=$app.CloseMainWindow();if(-not $app.WaitForExit(3500)){ $app.Kill();$app.WaitForExit() } }
        if ($externalFixture -and -not $externalFixture.Process.HasExited) {
            if (Get-Variable externalWindow -ErrorAction SilentlyContinue) { [ArgusDesktopProbe]::ShowWindowAsync($externalWindow,5) | Out-Null }
            $null=$externalFixture.Process.CloseMainWindow();if(-not $externalFixture.Process.WaitForExit(4000)){ $externalFixture.Process.Kill();$externalFixture.Process.WaitForExit() }
        }
    }
    return
}
if ($Mode -eq 'installed') {
    if (-not $BaselineCandidate) { throw 'Installed resource comparison requires the exact unbundled release executable.' }
    $baseline=(Resolve-Path -LiteralPath $BaselineCandidate).Path
    if ((Get-FileHash -LiteralPath $baseline -Algorithm SHA256).Hash -ne $telemetry.binarySha256) { throw 'Baseline and bundled MTT executables differ.' }
    if (Test-Path -LiteralPath (Join-Path (Split-Path $baseline) 'argus/Argus.exe')) { throw 'Baseline directory contains Argus.' }

    # Save the logical SQLite state. Reapply it only after the baseline closes,
    # so the same account, page, theme, geometry and settings start both runs.
    $env:MTT_ARGUS_STATE_CHECKPOINT=Join-Path $fixture.FullName 'seeded-profile.sqlite'
    @'
import os,sqlite3
with sqlite3.connect(os.environ["MTT_ARGUS_TEST_STATE"]) as source:
    with sqlite3.connect(os.environ["MTT_ARGUS_STATE_CHECKPOINT"]) as target:
        source.backup(target)
'@ | python -
    if ($LASTEXITCODE) { throw 'Could not checkpoint the comparison profile.' }
    $app=$null
    $hwnd=[IntPtr]::Zero
    try {
        $startup=[Diagnostics.Stopwatch]::StartNew()
        $app=Start-Process -FilePath $baseline -ArgumentList @('--open-folder',('"' + $fixture.FullName + '"')) -WorkingDirectory (Split-Path $baseline) -PassThru
        $hwnd=Wait-Until {
            $h=[ArgusDesktopProbe]::FindMtt([uint32]$app.Id)
            if ($h -ne [IntPtr]::Zero) { $h }
        } 'unbundled MTT visible main window' 55
        $telemetry.timings_ms.mtt_only_visible=$startup.ElapsedMilliseconds
        [ArgusDesktopProbe]::ShowWindowAsync($hwnd,3) | Out-Null
        Start-Sleep -Milliseconds 700
        [ArgusDesktopProbe]::SetWindowPos($hwnd,[IntPtr](-1),0,0,0,0,0x0013) | Out-Null
        Ensure-Foreground
        [ArgusDesktopProbe]::SetWindowPos($hwnd,[IntPtr](-2),0,0,0,0,0x0013) | Out-Null
        Start-Sleep -Seconds 2
        Measure-OwnedIdle 'mtt_only_idle' $app.Id
    } finally {
        if ($app -and -not $app.HasExited) {
            $null=$app.CloseMainWindow()
            if (-not $app.WaitForExit(12000)) { $app.Kill(); $app.WaitForExit() }
        }
        @'
import os,sqlite3
with sqlite3.connect(os.environ["MTT_ARGUS_STATE_CHECKPOINT"]) as source:
    with sqlite3.connect(os.environ["MTT_ARGUS_TEST_STATE"]) as target:
        source.backup(target)
'@ | python -
        if ($LASTEXITCODE) { throw 'Could not restore the identical starting profile.' }
    }
    # Source executable and profile are fresh processes; OS file caches are not flushed.
    # Same exact Argus executable and opaque renderer, with a new standalone profile.
    $raw=[Guid]::NewGuid().ToString('N')
    $identifier="dev.argus.taskmanager.mtt.probe.$raw"
    $oldRoaming=$env:APPDATA; $oldLocal=$env:LOCALAPPDATA
    $standalone=$null
    try {
        $env:APPDATA=Join-Path $fixture.FullName 'standalone-roaming'
        $env:LOCALAPPDATA=Join-Path $fixture.FullName 'standalone-local'
        $profile=(New-Item -ItemType Directory -Path (Join-Path $env:APPDATA $identifier) -Force).FullName
        $null=New-Item -ItemType Directory -Path $env:LOCALAPPDATA -Force
        Set-Content -LiteralPath (Join-Path $profile 'settings.json') -Encoding Ascii -Value '{"onboarding":999,"seenVersion":"0.10.1","closeToTray":false,"trayVisible":false,"hotkeyEnabled":false,"updateCheck":false,"updateNotify":false}'
        $standaloneNoticePreference=Join-Path $profile 'preferences.json'
        if(Test-Path -LiteralPath $standaloneNoticePreference){ throw 'Standalone portable notice control was not freshly initialized.' }
        $start=[Diagnostics.Stopwatch]::StartNew()
        $standalone=Start-Process -FilePath $argus -ArgumentList @('--identifier',$identifier,'--opaque-window') -WorkingDirectory (Split-Path $argus) -PassThru
        $standaloneWindow=Wait-Until { [ArgusDesktopProbe]::VisibleStandaloneArgus([uint32]$standalone.Id) } 'standalone Argus visible main window'
        $telemetry.timings_ms.argus_standalone_visible=$start.ElapsedMilliseconds
        $work=[Windows.Forms.Screen]::FromHandle($standaloneWindow).WorkingArea
        $w=[Math]::Min(940,$work.Width-40);$h=[Math]::Min(650,$work.Height-40)
        if (-not [ArgusDesktopProbe]::SetWindowPos($standaloneWindow,[IntPtr]::Zero,$work.Left+20,$work.Top+20,$w,$h,0x0014)) {
            throw 'Could not fit independent Argus positive control inside the desktop.'
        }
        $shell=New-Object -ComObject WScript.Shell
        $null=$shell.AppActivate($standalone.Id)
        $null=[ArgusDesktopProbe]::SetForegroundWindow($standaloneWindow)
        $null=Wait-Until { [ArgusDesktopProbe]::Pid([ArgusDesktopProbe]::GetForegroundWindow()) -eq $standalone.Id } 'independent Argus foreground for title row proof' 8
        Start-Sleep -Milliseconds 1200
        Capture-ArgusChrome $standaloneWindow 'standalone-positive' $false
        Capture-ArgusNavigation $standaloneWindow 'standalone-about-positive' $false
        Verify-StandalonePortableNotice $standaloneWindow $standaloneNoticePreference
        Write-Telemetry
        Write-Host "Baseline fresh-process launch to visible standalone HWND: $($telemetry.timings_ms.argus_standalone_visible) ms"
    } finally {
        $env:APPDATA=$oldRoaming; $env:LOCALAPPDATA=$oldLocal
        if ($standalone -and -not $standalone.HasExited) {
            $null=$standalone.CloseMainWindow()
            if (-not $standalone.WaitForExit(4000)) { $standalone.Kill(); $standalone.WaitForExit() }
        }
    }
}
$startupWatch=[Diagnostics.Stopwatch]::StartNew()
$externalFixture=$null
$app=Start-Process -FilePath $Candidate -ArgumentList @('--open-folder',('"' + $fixture.FullName + '"')) -WorkingDirectory (Split-Path $Candidate) -PassThru
try {
    $hwnd=Wait-Until {
        $h=[ArgusDesktopProbe]::FindMtt([uint32]$app.Id)
        if ($h -ne [IntPtr]::Zero -and [ArgusDesktopProbe]::Responds($h)) { $h }
    } 'visible and responsive MTT main window' 55
    $mttFirstResponsiveUtc=[DateTime]::UtcNow
    $telemetry.timings_ms.mtt_bundle_visible=$startupWatch.ElapsedMilliseconds
    Write-Telemetry
    Write-Host "MTT was visible before opening Argus: $($startupWatch.ElapsedMilliseconds) ms"
    if ($Mode -eq 'installed') {
        $prepared=Wait-Until { [ArgusDesktopProbe]::EmbeddedArgus($hwnd) } 'Argus prewarmed under MTT before any click' 20
        $preparedId=[ArgusDesktopProbe]::Pid($prepared)
        $spawnAfterVisible=((Get-Process -Id $preparedId).StartTime.ToUniversalTime()-$mttFirstResponsiveUtc).TotalMilliseconds
        $telemetry.timings_ms.argus_spawn_after_mtt_responsive=[Math]::Round($spawnAfterVisible,1)
        Write-Telemetry
        if ($spawnAfterVisible -lt 0) { throw 'Argus spawned before the first observed responsive visible MTT window.' }
        $ownedGuid=Get-OwnedArgusGuid $preparedId
        Assert-NoOwnedTray 'initial-hidden' $ownedGuid
        $embeddedNoticePreference=Get-OwnedArgusNoticePreferencePath $preparedId
        $initialNoticeState=Wait-Until {
            # Native placement can create the JSON before the frontend's
            # asynchronous preference migration is complete.
            if(Test-Path -LiteralPath $embeddedNoticePreference) {
                try { Read-PortableNoticePreference $embeddedNoticePreference } catch { }
            }
        } 'fresh initialized embedded Argus preference store' 10
        if ($initialNoticeState.present) {
            throw 'The actual newly prewarmed Argus already recorded a portable notice.'
        }
        if ([ArgusDesktopProbe]::IsWindowVisible($prepared)) { throw 'Prewarm unexpectedly showed its UI.' }
        if ([ArgusDesktopProbe]::VisibleStandaloneArgus($preparedId) -ne [IntPtr]::Zero) { throw 'An external Argus desktop window appeared.' }
        if ([ArgusDesktopProbe]::FindPicker([uint32]$app.Id) -ne [IntPtr]::Zero) { throw 'Installed MTT opened a file picker during startup.' }
        $telemetry.timings_ms.argus_hidden_embedded=$startupWatch.ElapsedMilliseconds
        Write-Telemetry
        Write-Host "Argus attached but not visible: $($startupWatch.ElapsedMilliseconds) ms after MTT launch"
    }
    [ArgusDesktopProbe]::ShowWindowAsync($hwnd,3) | Out-Null
    Start-Sleep -Milliseconds 700
    [ArgusDesktopProbe]::SetWindowPos($hwnd,[IntPtr](-1),0,0,0,0,0x0013) | Out-Null
    Ensure-Foreground
    [ArgusDesktopProbe]::SetWindowPos($hwnd,[IntPtr](-2),0,0,0,0,0x0013) | Out-Null
    Start-Sleep -Seconds 2
    Write-Host "Actual MTT DPI: $([ArgusDesktopProbe]::GetDpiForWindow($hwnd))"
    if ($Mode -eq 'installed') { Measure-OwnedIdle 'mtt_argus_prewarmed_hidden_idle' $app.Id $preparedId }
    Capture '00-explorer-before'
    Open-Argus
    if ($Mode -eq 'picker') {
        $dialog=Wait-Until {
            $h=[ArgusDesktopProbe]::FindPicker([uint32]$app.Id)
            if ($h -ne [IntPtr]::Zero) { $h }
        } 'visible MTT file picker'
        [ArgusDesktopProbe]::SetForegroundWindow($dialog) | Out-Null
        $null=Wait-Until { [ArgusDesktopProbe]::GetForegroundWindow() -eq $dialog } 'file picker foreground'
        [Windows.Forms.SendKeys]::SendWait('%n')
        [Windows.Forms.SendKeys]::SendWait($argus)
        [Windows.Forms.SendKeys]::SendWait('{ENTER}')
        Write-Host 'PASS actual native picker accepted the explicitly supplied Argus path'
    }
    try {
        $child=Wait-Until { Probe-Child } 'Argus is visible and parented under MTT' 25
        $clickMs=[Math]::Round(([Diagnostics.Stopwatch]::GetTimestamp()-$argusClickReleaseTicks)*1000.0/[Diagnostics.Stopwatch]::Frequency,1)
    } catch {
        if ($Mode -eq 'installed') {
            if (Find-Name 'Close Task Manager') {
                Write-Host 'Task manager tab was created; embedded visibility or pointer hit test failed.'
            } else {
                Write-Host 'Single physical menu click did not create a task manager tab.'
            }
        }
        throw
    }
    if ($Mode -eq 'installed') {
        $null=Wait-Until { Find-Name 'Close Task Manager' } 'single click opened actual task manager tab' 5
        Write-Host 'PASS single physical menu click opened task manager tab.'
    }
    Write-Host "PASS real Argus HWND ancestry and owner; child DPI $([ArgusDesktopProbe]::GetDpiForWindow($child))"
    Capture '02-mtt-first-argus'
    $argusId=[ArgusDesktopProbe]::Pid($child)
    if ($Mode -eq 'installed') {
        if ($argusId -ne $preparedId) { throw 'Click did not reuse the prepared instance.' }
        Assert-NoOwnedTray 'first-visible-tab' $ownedGuid
        if ([ArgusDesktopProbe]::FindPicker([uint32]$app.Id) -ne [IntPtr]::Zero) { throw 'Installed MTT opened a file picker.' }
        $telemetry.timings_ms.argus_tab_selected_visible=$clickMs
        Write-Telemetry
        Write-Host "Mouse release on Task Manager menu to observed embedded child visible: $clickMs ms (includes UIA/poll granularity)"
        $bounds=(Find-Name 'Close Task Manager').Current.BoundingRectangle
        $position=Rect $hwnd
        if (-not $bounds -or $bounds.Right -gt ($position.L+126*[ArgusDesktopProbe]::GetDpiForWindow($hwnd)/96+3) -or
            $bounds.Left -lt $position.L) { throw 'Argus tab close control is not in the fixed leftmost tab.' }
        [ArgusDesktopProbe]::Drag(($position.L+55),($position.T+18),($position.L+330))
        $boundsAfter=(Find-Name 'Close Task Manager').Current.BoundingRectangle
        if ($boundsAfter -ne $bounds -or [ArgusDesktopProbe]::Pid((Probe-Child)) -ne $argusId) {
            throw 'Dragging changed the pinned Argus tab or its embedded child.'
        }
        Write-Host 'Pinned Argus tab stays first and does not reorder.'
        Verify-EmbeddedPortableNotice $child $embeddedNoticePreference
        Start-Sleep -Seconds 2
        Measure-OwnedIdle 'mtt_argus_tab_open_idle' $app.Id $argusId
    }

    $view=Rect $child
    if ($Mode -eq 'installed') {
        Capture-ArgusChrome $child 'embedded-wide' $true
        Capture-ArgusNavigation $child 'embedded-wide-about-hidden' $true
        Verify-EmbeddedSearch $child 'embedded-wide-positive' 'explorer.exe'
        Capture '03-mtt-argus-type'
        Verify-EmbeddedSearch $child 'embedded-wide-no-match' 'bdexplorernonexistent803871'
        # Keep explicit legal information accessible without a permanent About tab.
        [Windows.Forms.SendKeys]::SendWait('^8')
        Start-Sleep -Milliseconds 850
        Capture 'embedded-settings-license-card'
        [Windows.Forms.SendKeys]::SendWait('^9')
        Start-Sleep -Milliseconds 850
        Capture 'embedded-explicit-about-access'
        [Windows.Forms.SendKeys]::SendWait('^8')
        Start-Sleep -Milliseconds 350
        [Windows.Forms.SendKeys]::SendWait('^{TAB}')
        Start-Sleep -Milliseconds 550
        # The real title search exists on Processes, not About. A hidden About
        # page accidentally reached by normal Ctrl+Tab would fail this input proof.
        Verify-EmbeddedSearch $child 'embedded-ctrl-tab-skips-about' 'explorer.exe'
    } else {
        [ArgusDesktopProbe]::Click([int](($view.L+$view.Rt)/2),[int]($view.T+23))
        [Windows.Forms.SendKeys]::SendWait('^f')
        [Windows.Forms.SendKeys]::SendWait('explorer')
        Start-Sleep -Milliseconds 600
        Capture '03-mtt-argus-type'
    }

    [ArgusDesktopProbe]::ShowWindowAsync($hwnd,9) | Out-Null
    Start-Sleep -Milliseconds 400
    [ArgusDesktopProbe]::SetWindowPos($hwnd,[IntPtr](-1),22,22,860,630,0x0040) | Out-Null
    Ensure-Foreground
    $resized=Wait-Until {
        $current=Probe-Child
        if ($current) {
            $r=Rect $current
            if (($r.Rt-$r.L) -lt ($view.Rt-$view.L)-30) { $r }
        }
    } 'Argus follows MTT resize'
    Write-Host "PASS resize: $($view.Rt-$view.L)x$($view.B-$view.T) to $($resized.Rt-$resized.L)x$($resized.B-$resized.T)"
    Capture '04-mtt-argus-resized'
    if ($Mode -eq 'installed') {
        $resizedChild=Probe-Child
        Capture-ArgusChrome $resizedChild 'embedded-resized' $true
        Capture-ArgusNavigation $resizedChild 'embedded-resized-about-hidden' $true
        Verify-EmbeddedSearch $resizedChild 'embedded-resized-positive' 'explorer.exe'
        Verify-EmbeddedSearch $resizedChild 'embedded-resized-no-match' 'bdexplorernonexistent803871'
    }

    $frame=Rect $hwnd
    Click-Client 190 18
    Start-Sleep -Milliseconds 500
    if (Probe-Child) { throw 'Argus still covers Explorer after switching tabs' }
    if (-not (Get-Process -Id $argusId -ErrorAction SilentlyContinue)) { throw 'Argus process ended during tab hide' }
    Write-Host 'PASS Explorer switch hides Argus but leaves its process alive'
    Capture '05-explorer-after-switch'
    Click-Name 'Task Manager' 55 18
    $child=Wait-Until { Probe-Child } 'return to existing Task Manager'
    if ([ArgusDesktopProbe]::Pid($child) -ne $argusId) { throw 'Task Manager tab unexpectedly respawned' }
    Write-Host 'PASS selecting Task Manager again uses existing process'
    Click-Name 'Close Task Manager' 110 18
    if ($Mode -eq 'installed') {
        if (Probe-Child) { throw 'Closing the installed tab did not hide Argus.' }
        Assert-NoOwnedTray 'tab-closed-prewarmed' $ownedGuid
        if (-not (Get-Process -Id $argusId -ErrorAction SilentlyContinue)) { throw 'Closing the bundled tab stopped its prewarmed process.' }
        # Re-maximize to match the initial file-manager idle comparison.
        [ArgusDesktopProbe]::ShowWindowAsync($hwnd,3) | Out-Null
        Start-Sleep -Seconds 2
        Measure-OwnedIdle 'mtt_argus_tab_closed_idle' $app.Id $argusId
    } else {
        $null=Wait-Until { -not (Get-Process -Id $argusId -ErrorAction SilentlyContinue) } 'owned process exits after tab close'
        Write-Host 'PASS tab close ends only the manually picked process'
    }
    Open-Argus
    $child=Wait-Until { Probe-Child } 'reopen the Task Manager tab' 25
    $reused=[ArgusDesktopProbe]::Pid($child) -eq $argusId
    if ($reused -ne ($Mode -eq 'installed')) { throw 'Argus reopen did not follow the expected process reuse rule.' }
    Capture '06-mtt-argus-reopened'
    Write-Host "PASS reopen reuses previously owned Argus: $reused"
    $id2=[ArgusDesktopProbe]::Pid($child)
    Click-Name 'Close Task Manager' 110 18
    if ($Mode -ne 'installed') {
        $null=Wait-Until { -not (Get-Process -Id $id2 -ErrorAction SilentlyContinue) } 'reopened process exits'
    }
    $shortcut=Start-Process -FilePath $Candidate -ArgumentList '--task-manager' -WorkingDirectory (Split-Path $Candidate) -PassThru
    if (-not $shortcut.WaitForExit(3000) -or $shortcut.ExitCode) { throw 'Shortcut did not hand off cleanly to existing MTT' }
    $child=Wait-Until { Probe-Child } 'shortcut opens a Task Manager tab in the existing MTT'
    Write-Host 'PASS --task-manager reused the visible MTT window and verified saved Argus path'
    Capture '07-mtt-argus-shortcut'
    $id3=[ArgusDesktopProbe]::Pid($child)
    if ($Mode -eq 'installed') {
        # Real outer-tab transitions. The close controls have their actual
        # accessibility names; neither coordinates nor screenshots alone
        # establish that the closed Explorer tab disappeared.
        $child=Close-ExplorerTabs $id3
        Capture '07a-argus-only'
        $telemetry.argus_only_proof+= [ordered]@{stage='all-explorer-tabs-closed'; explorerTabs=0; sameArgusPid=$id3; visible=$true}
        Write-Telemetry
        Open-FirstExplorer
        Assert-ReopenedExplorer $fixture.FullName
        Capture '07b-explorer-restored'
        if (-not (Get-Process -Id $id3 -ErrorAction SilentlyContinue)) { throw 'Reopening Explorer stopped the hidden Argus.' }
        $telemetry.argus_only_proof+= [ordered]@{stage='plus-explorer-restored'; explorerTabs=1; sameArgusPid=$id3; argusHidden=$true; currentPathRestored=$true; actualSavedView='list'; actualSavedPreview=$false}
        Write-Telemetry
        Click-Name 'Close Task Manager'
        $null=Wait-Until { -not (Find-Name 'Close Task Manager') -and @(Explorer-Closes).Count -eq 1 -and -not (Probe-Child) } 'closing Argus preserves the reopened Explorer' 5
        Open-Argus
        $child=Wait-Until { Probe-Child } 'Argus reopens after Explorer-only state' 12
        if ([ArgusDesktopProbe]::Pid($child) -ne $id3) { throw 'Argus reopened as a different process.' }
        $telemetry.argus_only_proof+= [ordered]@{stage='argus-close-with-explorer'; explorerTabs=1; reopenedSameArgusPid=$id3}
        Write-Telemetry
        # Introduce the independent instance only AFTER the matched resource
        # comparisons. It uses another identifier and another profile.
        $externalFixture=Start-ExternalArgusFixture
        $externalWindow=Wait-Until {
            [ArgusDesktopProbe]::VisibleStandaloneArgus([uint32]$externalFixture.Process.Id)
        } 'independent Argus visible window'
        [ArgusDesktopProbe]::ShowWindowAsync($externalWindow,0) | Out-Null
        Verify-TrayWithControl 'visible-tab-before-X' $ownedGuid $externalFixture.Guid
        Ensure-Foreground
        Capture '08-mtt-before-main-X'
        $owned=Get-Process -Id $id3
        Start-CloseSampler $child $id3
        $release=[ArgusDesktopProbe]::ClickMainClose($hwnd,$true)
        Observe-Close 'actual-main-X-visible-Argus' $release $child $id3
        if (-not $owned.WaitForExit(10000)) { throw 'Owned Argus survived actual MTT top-right X.' }
        if ($externalFixture.Process.HasExited) { throw 'MTT X also stopped unrelated standalone Argus.' }
        Verify-TrayWithControl 'visible-tab-after-X' $ownedGuid $externalFixture.Guid
        $telemetry.close_proof+= [ordered]@{ path='actual-main-X-visible-Argus'; ownedExited=$true; externalAlive=$true }
        Write-Telemetry

        if ($CloseTimingDiagnostic) {
            # Compare native SC_CLOSE on a fresh same-version OFF instance.
            # No substitute for a real X: distinguish message delivery from
            # custom tab-bar click handling and the separate exit cleanup.
            if ((Read-ResidentPreference) -ne 'false') { throw 'Native close comparison requires the explicit OFF fixture.' }
            $app=Start-Process -FilePath $Candidate -ArgumentList @('--open-folder',('"' + $fixture.FullName + '"')) -WorkingDirectory (Split-Path $Candidate) -PassThru
            $hwnd=Wait-Until { $h=[ArgusDesktopProbe]::FindMtt([uint32]$app.Id); if ($h -and [ArgusDesktopProbe]::Responds($h)) { $h } } 'native close instance ready' 55
            $null=Wait-Until { [ArgusDesktopProbe]::EmbeddedArgus($hwnd) } 'native close instance prewarmed' 20
            [ArgusDesktopProbe]::ShowWindowAsync($hwnd,3) | Out-Null
            Start-Sleep -Milliseconds 700
            Ensure-Foreground
            Open-Argus
            $child=Wait-Until { Probe-Child } 'native close comparison visible embedded Argus' 12
            $owned=Get-Process -Id ([ArgusDesktopProbe]::Pid($child))
            $ownedGuid=Get-OwnedArgusGuid $owned.Id
            Capture '08n-before-native-SC_CLOSE'
            Start-CloseSampler $child $owned.Id
            $release=[ArgusDesktopProbe]::PostNativeClose($hwnd,[uint32]$app.Id)
            Observe-Close 'native-SC_CLOSE-visible-Argus' $release $child $owned.Id
            if (-not $owned.WaitForExit(10000) -or $externalFixture.Process.HasExited) { throw 'Native SC_CLOSE did not clean only the owned Argus.' }
            Assert-NoOwnedTray 'native-SC_CLOSE-after-exit' $ownedGuid
            Write-Telemetry
            if ($script:closeTimingFailures.Count) { throw ('Native close diagnostic retained failures: ' + ($script:closeTimingFailures -join '; ')) }
            Write-Host 'PASS physical X and native SC_CLOSE independent visibility/exit bounds on exact artifact.'
            return
        }
        # Exercise the other shutdown path too: prewarm hidden, do not open
        # Task Manager, close the actual MTT window with its own X button.
        $app=Start-Process -FilePath $Candidate -ArgumentList @('--open-folder',('"' + $fixture.FullName + '"')) -WorkingDirectory (Split-Path $Candidate) -PassThru
        $hwnd=Wait-Until {
            $h=[ArgusDesktopProbe]::FindMtt([uint32]$app.Id)
            if ($h -ne [IntPtr]::Zero -and [ArgusDesktopProbe]::Responds($h)) { $h }
        } 'second MTT launch' 55
        $hidden=Wait-Until { [ArgusDesktopProbe]::EmbeddedArgus($hwnd) } 'second launch prewarmed hidden Argus' 20
        if ([ArgusDesktopProbe]::IsWindowVisible($hidden)) { throw 'Independent second launch showed Argus without a tab.' }
        $owned=Get-Process -Id ([ArgusDesktopProbe]::Pid($hidden))
        $ownedGuid=Get-OwnedArgusGuid $owned.Id
        Verify-TrayWithControl 'hidden-before-X' $ownedGuid $externalFixture.Guid
        Ensure-Foreground
        Capture '09-mtt-hidden-before-main-X'
        $release=[ArgusDesktopProbe]::ClickMainClose($hwnd,$true)
        Observe-Close 'actual-main-X-hidden-Argus' $release $hidden $owned.Id
        if (-not $owned.WaitForExit(10000)) { throw 'Hidden prewarmed Argus survived MTT X.' }
        if ($externalFixture.Process.HasExited) { throw 'Second MTT X killed unrelated standalone Argus.' }
        Verify-TrayWithControl 'hidden-after-X' $ownedGuid $externalFixture.Guid
        $telemetry.close_proof+= [ordered]@{ path='actual-main-X-hidden-Argus'; ownedExited=$true; externalAlive=$true }
        Write-Telemetry

        # Closing a sole open Task Manager tab is a normal actual exit, not
        # a return to a ghost Explorer backing slot.
        $app=Start-Process -FilePath $Candidate -ArgumentList @('--open-folder',('"' + $fixture.FullName + '"')) -WorkingDirectory (Split-Path $Candidate) -PassThru
        $hwnd=Wait-Until {
            $h=[ArgusDesktopProbe]::FindMtt([uint32]$app.Id)
            if ($h -ne [IntPtr]::Zero -and [ArgusDesktopProbe]::Responds($h)) { $h }
        } 'last-Argus-close instance ready' 55
        Ensure-Foreground
        Open-Argus
        $child=Wait-Until { Probe-Child } 'Task Manager ready before last-tab test' 25
        $owned=Get-Process -Id ([ArgusDesktopProbe]::Pid($child))
        $ownedGuid=Get-OwnedArgusGuid $owned.Id
        $child=Close-ExplorerTabs $owned.Id
        Capture '09a-last-argus-tab-only'
        Verify-TrayWithControl 'last-argus-tab-before-close' $ownedGuid $externalFixture.Guid
        Ensure-Foreground
        Click-Name 'Close Task Manager' -MeasureRelease
        Observe-Close 'actual-last-Argus-tab-X' $script:argusClickReleaseTicks $child $owned.Id
        if (-not $owned.WaitForExit(10000) -or $externalFixture.Process.HasExited) { throw 'Last Argus tab close did not clean only the owned process.' }
        Verify-TrayWithControl 'last-argus-tab-after-close' $ownedGuid $externalFixture.Guid
        $telemetry.argus_only_proof+= [ordered]@{stage='last-argus-tab-closed'; ownedExited=$true; externalAlive=$true}
        Write-Telemetry

        # A hidden prewarm is not an open tab. Closing the last real Explorer
        # must retain the original normal-exit rule.
        $app=Start-Process -FilePath $Candidate -ArgumentList @('--open-folder',('"' + $fixture.FullName + '"')) -WorkingDirectory (Split-Path $Candidate) -PassThru
        $hwnd=Wait-Until {
            $h=[ArgusDesktopProbe]::FindMtt([uint32]$app.Id)
            if ($h -ne [IntPtr]::Zero -and [ArgusDesktopProbe]::Responds($h)) { $h }
        } 'last-Explorer-close instance ready' 55
        $hidden=Wait-Until { [ArgusDesktopProbe]::EmbeddedArgus($hwnd) } 'hidden prewarm before closing Explorer' 20
        $owned=Get-Process -Id ([ArgusDesktopProbe]::Pid($hidden))
        $ownedGuid=Get-OwnedArgusGuid $owned.Id
        Ensure-Foreground
        if ((Find-Name 'Close Task Manager') -or [ArgusDesktopProbe]::IsWindowVisible($hidden)) {
            throw 'Prewarm incorrectly created a visible Task Manager tab.'
        }
        while (@(Explorer-Closes).Count -gt 1) {
            $count=@(Explorer-Closes).Count
            Click-Name 'Close tab'
            $null=Wait-Until { @(Explorer-Closes).Count -lt $count } 'extra Explorer tab removed' 5
        }
        if (@(Explorer-Closes).Count -ne 1) { throw 'Expected exactly one final Explorer tab.' }
        Click-Name 'Close tab' -MeasureRelease
        Observe-Close 'actual-last-Explorer-tab-X-with-hidden-prewarm' $script:argusClickReleaseTicks $hidden $owned.Id
        if (-not $owned.WaitForExit(10000) -or $externalFixture.Process.HasExited) { throw 'Final Explorer tab close did not clean only the owned hidden process.' }
        Verify-TrayWithControl 'last-explorer-tab-after-close' $ownedGuid $externalFixture.Guid
        $telemetry.argus_only_proof+= [ordered]@{stage='last-explorer-tab-closed-hidden-prewarm'; ownedExited=$true; externalAlive=$true}
        Write-Telemetry

        # Immediate X during launch scheduling: no delay, no Argus tab click.
        # A second near-deadline close exercises the pending-spawn boundary.
        # Neither assumes the worker was actually in CreateProcess when clicked.
        foreach ($extraDelay in @(0,400)) {
            $app=Start-Process -FilePath $Candidate -ArgumentList @('--open-folder',('"' + $fixture.FullName + '"')) -WorkingDirectory (Split-Path $Candidate) -PassThru
            $hwnd=Wait-Until {
                $h=[ArgusDesktopProbe]::FindMtt([uint32]$app.Id)
                if ($h -ne [IntPtr]::Zero -and [ArgusDesktopProbe]::Responds($h)) { $h }
            } 'early-close MTT visible and responsive' 55
            $earlyVisibleTicks=[Diagnostics.Stopwatch]::GetTimestamp()
            if ([ArgusDesktopProbe]::GetForegroundWindow() -ne $hwnd) {
                [ArgusDesktopProbe]::SetForegroundWindow($hwnd) | Out-Null
            }
            if ($extraDelay) { Start-Sleep -Milliseconds $extraDelay }
            # Observe any direct Argus child present before X without reading
            # arbitrary process details. After X, the stale parent PID still
            # identifies any live orphan from this invocation.
            $rootPid=$app.Id
            $beforeX=@([MttOwnedMetrics]::Capture([uint32]$rootPid) | Where-Object { $_.Name -eq 'argus.exe' })
            $earlyTrayGuids=@($beforeX | ForEach-Object { Get-OwnedArgusGuid $_.Pid })
            $earlyReleaseTicks=[ArgusDesktopProbe]::ClickMainClose($hwnd,$true)
            $earlyClickMs=[Math]::Round(($earlyReleaseTicks-$earlyVisibleTicks)*1000.0/[Diagnostics.Stopwatch]::Frequency,1)
            $earlyOwnedPid=if ($beforeX.Count -eq 1) { [uint32]$beforeX[0].Pid } else { [uint32]0 }
            $earlyHwnd=[ArgusDesktopProbe]::EmbeddedArgus($hwnd)
            Observe-Close 'actual-main-X-early' $earlyReleaseTicks $earlyHwnd $earlyOwnedPid
            Start-Sleep -Milliseconds 1000
            $remaining=@(Get-CimInstance Win32_Process -Filter "Name='argus.exe' AND ParentProcessId=$rootPid")
            if ($remaining.Count) { throw "Early actual MTT X orphaned owned Argus PID(s): $($remaining.ProcessId -join ', ')." }
            foreach ($guid in $earlyTrayGuids) { Assert-NoOwnedTray 'early-X-after-exit' $guid }
            if ($externalFixture.Process.HasExited -or [ArgusDesktopProbe]::TrayResult($externalFixture.Guid) -ne 0) {
                throw 'Early actual MTT X affected the independent Argus fixture.'
            }
            $telemetry.close_proof+= [ordered]@{
                path=if($extraDelay -eq 0){'actual-main-X-immediate'}else{'actual-main-X-near-prewarm-deadline'}
                visibleToMouseRelease_ms=$earlyClickMs
                requestedExtraDelay_ms=$extraDelay
                observedArgusChildrenBeforeX=$beforeX.Count
                remainingOwnedArgusProcesses=$remaining.Count
                checkedTrayGuids=$earlyTrayGuids.Count
                externalAlive=$true
            }
            Write-Telemetry
        }
        Write-Host 'PASS actual main-window X cleaned visible and hidden owned Argus, and no direct Argus child survived either early-X check; external Argus and its tray icon survived.'

        if ($ProofScope -eq 'CloseAndTabs') { return }

        # Deterministic pending file work without a giant file: real
        # CF_HDROP paste to a same-name destination, then actual conflict
        # controls. Test both an Argus-only window's X and explicit tray Exit
        # from a normally hidden root that must restore its conflict UI.
        foreach ($closeMode in @('argus-only','tray')) {
            $env:MTT_TEST_TRAY_CLOSE=if ($closeMode -eq 'tray') { 'true' } else { 'false' }
            @'
import os, sqlite3
with sqlite3.connect(os.environ["MTT_ARGUS_TEST_STATE"]) as db:
    db.execute("INSERT OR REPLACE INTO user_preferences(key,value) VALUES ('minimize_to_tray',?)",(os.environ["MTT_TEST_TRAY_CLOSE"],))
'@ | python -
            if ($LASTEXITCODE) { throw 'Cannot seed disposable tray preference.' }
            $copySource=New-Item -ItemType Directory -Path (Join-Path $fixture.FullName "close-copy-source-$closeMode") -Force
            $copyTarget=New-Item -ItemType Directory -Path (Join-Path $fixture.FullName "close-copy-destination-$closeMode") -Force
            $sourceFile=Join-Path $copySource.FullName 'close-copy-conflict.txt'
            $targetFile=Join-Path $copyTarget.FullName 'close-copy-conflict.txt'
            Set-Content -LiteralPath $sourceFile -Value 'synthetic source for close conflict'
            Set-Content -LiteralPath $targetFile -Value 'destination must survive skipped or cancelled copy'
            $sourceHash=(Get-FileHash -LiteralPath $sourceFile).Hash
            $targetHash=(Get-FileHash -LiteralPath $targetFile).Hash
            $app=Start-Process -FilePath $Candidate -ArgumentList @('--open-folder',('"' + $copyTarget.FullName + '"')) -WorkingDirectory (Split-Path $Candidate) -PassThru
            $hwnd=Wait-Until {
                $h=[ArgusDesktopProbe]::FindMtt([uint32]$app.Id)
                if ($h -ne [IntPtr]::Zero -and [ArgusDesktopProbe]::Responds($h)) { $h }
            } 'file-conflict close instance ready' 55
            $hidden=Wait-Until { [ArgusDesktopProbe]::EmbeddedArgus($hwnd) } 'prewarm before copy-conflict close' 20
            $owned=Get-Process -Id ([ArgusDesktopProbe]::Pid($hidden))
            $ownedGuid=Get-OwnedArgusGuid $owned.Id
            Ensure-Foreground
            $sources=[Collections.Specialized.StringCollection]::new()
            $null=$sources.Add($sourceFile)
            $data=[Windows.Forms.DataObject]::new()
            $data.SetFileDropList($sources)
            $data.SetData('Preferred DropEffect',[IO.MemoryStream]::new([BitConverter]::GetBytes([int]1)))
            [Windows.Forms.Clipboard]::SetDataObject($data,$true)
            [Windows.Forms.SendKeys]::SendWait('^v')
            $null=Wait-Until { Find-Name 'Skip' } 'real same-name copy conflict awaits input' 20
            Capture "10-copy-conflict-before-close-$closeMode"
            if ($closeMode -eq 'argus-only') {
                Open-Argus
                $child=Wait-Until { Probe-Child } 'Argus visible during the pending file operation' 20
                if ([ArgusDesktopProbe]::Pid($child) -ne $owned.Id) { throw 'Filework test unexpectedly started another Argus.' }
                $child=Close-ExplorerTabs $owned.Id
                Capture '10a-argus-only-with-pending-copy'
                $null=[ArgusDesktopProbe]::ClickMainClose($hwnd,$true)
                $null=Wait-Until { -not $app.HasExited -and [ArgusDesktopProbe]::IsWindowVisible($hwnd) -and
                    -not [ArgusDesktopProbe]::IsWindowVisible($child) -and (Find-Name 'Skip') } 'Argus-only X deferred without covering conflict' 8
                $resolution='Skip'
            } else {
                $null=[ArgusDesktopProbe]::ClickMainClose($hwnd,$true)
                $null=Wait-Until { -not $app.HasExited -and -not [ArgusDesktopProbe]::IsWindowVisible($hwnd) } 'ordinary close-to-tray hides a live copy' 8
                if ($owned.HasExited) { throw 'Ordinary close-to-tray incorrectly exited owned Argus.' }
                Invoke-ExactMttTrayExit
                $null=Wait-Until { -not $app.HasExited -and [ArgusDesktopProbe]::IsWindowVisible($hwnd) -and (Find-Name 'Skip') } 'explicit tray Exit reveals the still-pending copy conflict' 8
                $resolution='Cancel'
            }
            Capture "11-copy-conflict-close-deferred-$closeMode"
            Ensure-Foreground
            Click-Name $resolution
            if (-not $app.WaitForExit(12000) -or -not $owned.WaitForExit(10000)) {
                throw "Deferred $closeMode close did not complete after the real file conflict was resolved."
            }
            if ((Get-FileHash -LiteralPath $sourceFile).Hash -ne $sourceHash -or
                (Get-FileHash -LiteralPath $targetFile).Hash -ne $targetHash) {
                throw "Closing during $resolution changed source or destination data."
            }
            if ($externalFixture.Process.HasExited) { throw 'Deferred close stopped independent Argus.' }
            Verify-TrayWithControl "file-conflict-after-deferred-exit-$closeMode" $ownedGuid $externalFixture.Guid
            $telemetry.file_operation_close_proof+= [ordered]@{
                input=$closeMode; windowAndConflictVisibleDuringDeferral=$true
                resolvedWith=$resolution; mttExited=$true; ownedArgusExited=$true
                sourceUnchanged=$true; destinationUnchanged=$true; externalArgusAlive=$true
            }
            Write-Telemetry
            Write-Host "PASS $closeMode actual close preserved accessible filework; $resolution led to exit with both file hashes unchanged."
        }

        . $residentProof
        . $residentStartupProof

    } else {
        $null=$app.CloseMainWindow()
        $null=Wait-Until { -not (Get-Process -Id $id3 -ErrorAction SilentlyContinue) } 'WM_CLOSE also closes the only owned child'
        Write-Host 'PASS WM_CLOSE cleans the manually picked Argus'
    }
} catch {
    if ($hwnd) { try { Capture 'failed-stage' } catch {} }
    throw
} finally {
    if ($script:closeSampler) { $script:closeSampler.Dispose(); $script:closeSampler=$null }
    if (-not $app.HasExited) {
        $null=$app.CloseMainWindow()
        if (-not $app.WaitForExit(3500)) { $app.Kill() }
    }
    if ($externalFixture -and -not $externalFixture.Process.HasExited) {
        if (Get-Variable externalWindow -ErrorAction SilentlyContinue) {
            [ArgusDesktopProbe]::ShowWindowAsync($externalWindow,5) | Out-Null
        }
        $null=$externalFixture.Process.CloseMainWindow()
        if (-not $externalFixture.Process.WaitForExit(4000)) {
            $externalFixture.Process.Kill()
            $externalFixture.Process.WaitForExit()
        }
    }
    if ($Mode -ne 'installed') { Remove-Item -LiteralPath $argus -Force -ErrorAction SilentlyContinue }
}

