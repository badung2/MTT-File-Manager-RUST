param([ValidateSet('matched','mixed')][string]$Mode = 'matched')
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
Add-Type -ReferencedAssemblies System.Windows.Forms,System.Drawing -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

public static class ArgusEmbedProbe {
  [StructLayout(LayoutKind.Sequential)] struct RECT { public int l,t,r,b; }
  [StructLayout(LayoutKind.Sequential)] struct POINT { public int x,y; public POINT(int x,int y) { this.x=x;this.y=y;} }
  [StructLayout(LayoutKind.Sequential)] struct GUI { public int cbSize,flags; public IntPtr active,focus,capture,menuOwner,moveSize,caret; public RECT caretRect; }
  [DllImport("user32.dll",SetLastError=true)] static extern IntPtr SetParent(IntPtr child,IntPtr parent);
  [DllImport("user32.dll")] static extern IntPtr GetParent(IntPtr hwnd);
  [DllImport("user32.dll",SetLastError=true,EntryPoint="GetWindowLongPtrW")] static extern IntPtr GetWindowLongPtr(IntPtr hwnd,int index);
  [DllImport("user32.dll",SetLastError=true,EntryPoint="SetWindowLongPtrW")] static extern IntPtr SetWindowLongPtr(IntPtr hwnd,int index,IntPtr value);
  [DllImport("user32.dll",SetLastError=true)] static extern bool SetWindowPos(IntPtr hwnd,IntPtr after,int x,int y,int cx,int cy,uint flags);
  [DllImport("user32.dll")] static extern IntPtr GetWindowDpiAwarenessContext(IntPtr hwnd);
  [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
  [DllImport("user32.dll")] static extern bool AreDpiAwarenessContextsEqual(IntPtr a,IntPtr b);
  [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr hwnd);
  [DllImport("user32.dll")] static extern int GetAwarenessFromDpiAwarenessContext(IntPtr context);
  [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr hwnd,int cmd);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
  [DllImport("user32.dll")] static extern bool IsWindow(IntPtr hwnd);
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd,out RECT rect);
  [DllImport("user32.dll")] static extern bool PostMessage(IntPtr hwnd,uint msg,IntPtr wp,IntPtr lp);
  [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr hwnd,uint msg,IntPtr wp,IntPtr lp);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
  [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT p);
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hwnd);
  [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint tid,ref GUI info);
  [DllImport("user32.dll")] static extern bool SetCursorPos(int x,int y);
  [DllImport("user32.dll")] static extern void mouse_event(uint flags,uint dx,uint dy,int data,UIntPtr extra);
  [DllImport("kernel32.dll")] static extern void SetLastError(uint code);


  [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
  [DllImport("user32.dll", SetLastError=true)] static extern bool AttachThreadInput(uint from,uint to,bool attach);
  [DllImport("user32.dll")] static extern IntPtr SetActiveWindow(IntPtr hwnd);
  [DllImport("user32.dll",SetLastError=true)] static extern IntPtr SetFocus(IntPtr hwnd);
  [DllImport("user32.dll")] static extern IntPtr GetFocus();
  [DllImport("user32.dll")] static extern void keybd_event(byte key,byte scan,uint flags,UIntPtr extra);
  static void Key(byte key,bool up) { keybd_event(key,0,up?2u:0u,UIntPtr.Zero); }
  static string PrepareProfile() {
    var id="dev.argus.taskmanager.probe."+Guid.NewGuid().ToString("N");
    string dir=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),id);
    Directory.CreateDirectory(dir);
    File.WriteAllText(Path.Combine(dir,"settings.json"),"{\"onboarding\":999,\"seenVersion\":\"0.10.1\",\"closeToTray\":false,\"theme\":\"dark\"}");
    return id;
  }
  static Process Start(string exe,string id) {
    return Process.Start(new ProcessStartInfo(exe,"--identifier "+id+" --opaque-window") {
      UseShellExecute=false, WorkingDirectory=Path.GetDirectoryName(exe)
    });
  }
  static void KeyboardInput(Form form, Panel panel, IntPtr childHwnd, int childPid,string output) {
    var p=panel.PointToScreen(new Point(panel.Width/2,18));
    SetForegroundWindow(form.Handle); SetCursorPos(p.X,p.Y);
    mouse_event(0x0002,0,0,0,UIntPtr.Zero); mouse_event(0x0004,0,0,0,UIntPtr.Zero);
    Pump(200);
    uint pid; var tid=GetWindowThreadProcessId(childHwnd,out pid);
    var self=GetCurrentThreadId();
    var attached=AttachThreadInput(self,tid,true);
    if(!attached) Console.WriteLine("AttachThreadInput failed: "+Marshal.GetLastWin32Error());
    try {
      if(attached) { SetActiveWindow(form.Handle); SetFocus(childHwnd); }
      var gui=new GUI {cbSize=Marshal.SizeOf(typeof(GUI))};
      var target=GetGUIThreadInfo(tid,ref gui)&&GetPid(gui.focus)==(uint)childPid;
      Console.WriteLine("Focus after real click and scoped AttachThreadInput: "+target+
        "; calling thread focused child="+(GetFocus()==childHwnd));
      // Focus the actual process-search field at top center, then type via OS input.
      SetCursorPos(p.X,p.Y);
      mouse_event(0x0002,0,0,0,UIntPtr.Zero); mouse_event(0x0004,0,0,0,UIntPtr.Zero);
      Pump(300);
      Key(0x11,false);Key(0x46,false);Key(0x46,true);Key(0x11,true);
      foreach(char ch in "EXPLORER") { Key((byte)ch,false); Key((byte)ch,true); }
      Pump(550);
      Capture(panel,childHwnd,childPid,output,"06-explorer-search");
      // Searching for an impossible name must visibly change the same process list.
      Key(0x11,false);Key(0x41,false);Key(0x41,true);Key(0x11,true);
      foreach(char ch in "NOARGUSPROBEMATCH") { Key((byte)ch,false); Key((byte)ch,true); }
      Pump(550);
      Capture(panel,childHwnd,childPid,output,"07-no-hit-search");
    } finally { if(attached) AttachThreadInput(self,tid,false); }
  }

  static void Assert(bool yes,string message) { if (!yes) throw new InvalidOperationException(message); Console.WriteLine("PASS " + message); }
  static void Pump(int ms) {
    var sw=Stopwatch.StartNew();
    do { Application.DoEvents(); Thread.Sleep(20); } while(sw.ElapsedMilliseconds<ms);
  }
  static uint GetPid(IntPtr h) { uint pid; GetWindowThreadProcessId(h,out pid); return pid; }
  static IntPtr FindWindow(Process p) {
    var sw=Stopwatch.StartNew();
    while(sw.ElapsedMilliseconds<25000) {
      p.Refresh();
      if (p.HasExited) throw new InvalidOperationException("Argus exited before main HWND, exit code " + p.ExitCode);
      var h=p.MainWindowHandle;
      if(h!=IntPtr.Zero && IsWindowVisible(h) && GetPid(h)==(uint)p.Id) {
        Console.WriteLine("Argus main HWND appeared after " + sw.ElapsedMilliseconds + " ms"); return h;
      }
      Pump(100);
    }
    throw new TimeoutException("Argus remained alive but had no visible owned main HWND after 25 s");
  }
  static void Move(IntPtr h, Panel panel) {
    if(!SetWindowPos(h,IntPtr.Zero,0,0,panel.ClientSize.Width,panel.ClientSize.Height,0x0034))
      throw new Win32Exception(Marshal.GetLastWin32Error(),"SetWindowPos");
  }
  static void AssertRect(IntPtr h,Panel panel,string stage) {
    RECT r; GetWindowRect(h,out r);
    var p=panel.PointToScreen(Point.Empty);
    Assert(r.l==p.X && r.t==p.Y && r.r-r.l==panel.Width && r.b-r.t==panel.Height,stage+
      ": child " + (r.r-r.l) + "x" + (r.b-r.t) + ", panel " + panel.Width + "x" + panel.Height);
  }
  static void Capture(Panel panel,IntPtr hwnd,int pid,string output,string name) {
    Point p=panel.PointToScreen(Point.Empty);
    var at=WindowFromPoint(new POINT(p.X+panel.Width/2,p.Y+panel.Height/2));
    Assert(GetPid(at)==(uint)pid,name+": Argus owns center screen point");
    using(var bmp=new Bitmap(panel.Width,panel.Height)) {
      using(var g=Graphics.FromImage(bmp)) g.CopyFromScreen(p,Point.Empty,bmp.Size);
      var colors=new System.Collections.Generic.HashSet<int>();
      for (int y=10;y<bmp.Height-10;y+=7) for (int x=10;x<bmp.Width-10;x+=7) colors.Add(bmp.GetPixel(x,y).ToArgb());
      bmp.Save(Path.Combine(output,name+".png"),ImageFormat.Png);
      Console.WriteLine(name+": distinct sampled colors="+colors.Count);
      Assert(colors.Count>15,name+": nonblank actual desktop pixels");
    }
  }
  static void CloseOwned(Process p, IntPtr h) {
    if (p==null || p.HasExited) return;
    if (h!=IntPtr.Zero && IsWindow(h) && GetPid(h)==(uint)p.Id) PostMessage(h,0x0010,IntPtr.Zero,IntPtr.Zero);
    var sw=Stopwatch.StartNew();
    while(!p.HasExited && sw.ElapsedMilliseconds<5000) Pump(200);
    if(!p.HasExited) throw new InvalidOperationException("Argus did not exit within 5 s of WM_CLOSE");
    Console.WriteLine("PASS owned Argus process exited gracefully");
  }
  public static void Run(string exe,string output,string mode) {
    Process child=null, independent=null;
    IntPtr originalDpi=IntPtr.Zero, childHwnd=IntPtr.Zero, independentHwnd=IntPtr.Zero;
    Form form=null;
    try {
      Console.WriteLine("OS " + Environment.OSVersion + "; session=" + Process.GetCurrentProcess().SessionId +
        "; interactive=" + Environment.UserInteractive + "; display=" + Screen.PrimaryScreen.Bounds);
      Assert(Environment.UserInteractive,"runner has interactive user session");
      string embeddedProfile=PrepareProfile(), independentProfile=PrepareProfile();
      independent=Start(exe,independentProfile); independentHwnd=FindWindow(independent);
      ShowWindow(independentHwnd,0);
      child=Start(exe,embeddedProfile);
      childHwnd=FindWindow(child);
      var childDpi=GetWindowDpiAwarenessContext(childHwnd);
      var actual=GetAwarenessFromDpiAwarenessContext(childDpi);
      Console.WriteLine("Argus initial DPI awareness level="+actual+" DPI="+GetDpiForWindow(childHwnd));
      originalDpi=SetThreadDpiAwarenessContext(mode=="matched"?childDpi:new IntPtr(actual==0?-4:-1));
      if(originalDpi==IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error(),"SetThreadDpiAwarenessContext");
      form=new Form {Text="Argus embedding probe",StartPosition=FormStartPosition.Manual,Location=new Point(20,20),
        ClientSize=new Size(920,630),TopMost=true,FormBorderStyle=FormBorderStyle.FixedSingle,AutoScaleMode=AutoScaleMode.None};
      var label=new Label {Dock=DockStyle.Top,Text="SYNTHETIC HOST:  Explorer  |  Task Manager",Height=26};
      var panel=new Panel {Dock=DockStyle.Fill,BackColor=Color.FromArgb(32,32,32)};
      form.Controls.Add(panel);
      form.Controls.Add(label);
      form.Show(); form.Activate();
      Pump(250);
      var hostDpi=GetWindowDpiAwarenessContext(panel.Handle);
      var same=AreDpiAwarenessContextsEqual(hostDpi,childDpi);
      Console.WriteLine("Panel DPI="+GetDpiForWindow(panel.Handle)+" awareness="+GetAwarenessFromDpiAwarenessContext(hostDpi)+" matches="+same);
      Assert(same==(mode=="matched"),"requested DPI awareness comparison actually exercised");
      var old=GetWindowLongPtr(childHwnd,-16).ToInt64();
      SetLastError(0);
      var prev=SetWindowLongPtr(childHwnd,-16,new IntPtr((old & ~0x80CF0000L)|0x40000000L));
      if(prev==IntPtr.Zero && Marshal.GetLastWin32Error()!=0) throw new Win32Exception(Marshal.GetLastWin32Error(),"set WS_CHILD");
      SetLastError(0);
      var previousParent=SetParent(childHwnd,panel.Handle);
      var parentError=Marshal.GetLastWin32Error();
      if(previousParent==IntPtr.Zero && parentError!=0) throw new Win32Exception(parentError,"SetParent");
      Assert(GetParent(childHwnd)==panel.Handle,"cross-process HWND parent is the host panel");
      Console.WriteLine("Argus after SetParent DPI="+GetDpiForWindow(childHwnd)+" awareness="+
        GetAwarenessFromDpiAwarenessContext(GetWindowDpiAwarenessContext(childHwnd)));
      var ui=SendMessage(panel.Handle,0x0129,IntPtr.Zero,IntPtr.Zero).ToInt64()&3;
      PostMessage(childHwnd,0x0127,new IntPtr(0x00030002),IntPtr.Zero);
      if(ui!=0) PostMessage(childHwnd,0x0127,new IntPtr((ui<<16)|1),IntPtr.Zero);
      Move(childHwnd,panel); ShowWindow(childHwnd,5);
      Pump(1250); AssertRect(childHwnd,panel,"initial sizing");
      Capture(panel,childHwnd,child.Id,output,"01-embedded");
      form.ClientSize=new Size(840,550); Move(childHwnd,panel);
      Pump(600); AssertRect(childHwnd,panel,"resize");
      Capture(panel,childHwnd,child.Id,output,"02-resized");
      ShowWindow(childHwnd,0); panel.Visible=false;
      Pump(250); Assert(!IsWindowVisible(childHwnd) && !child.HasExited,"tab hide leaves process alive");
      panel.Visible=true; Move(childHwnd,panel); ShowWindow(childHwnd,5);
      Pump(600); Assert(IsWindowVisible(childHwnd),"tab show restores child HWND");
      Capture(panel,childHwnd,child.Id,output,"03-shown");
      var point=panel.PointToScreen(new Point(panel.Width*2/3,panel.Height*2/3));
      var hit=WindowFromPoint(new POINT(point.X,point.Y));
      Assert(GetPid(hit)==(uint)child.Id,"pointer reaches Argus after tab show");
      SetForegroundWindow(form.Handle); SetCursorPos(point.X,point.Y);
      mouse_event(0x0002,0,0,0,UIntPtr.Zero); mouse_event(0x0004,0,0,0,UIntPtr.Zero);
      Pump(300);
      uint pid; var tid=GetWindowThreadProcessId(childHwnd,out pid);
      var gui=new GUI {cbSize=Marshal.SizeOf(typeof(GUI))};
      var focus=GetGUIThreadInfo(tid,ref gui)&&GetPid(gui.focus)==(uint)child.Id;
      Console.WriteLine("Observed focus on Argus after click: "+focus);
      mouse_event(0x0800,0,0,-720,UIntPtr.Zero);
      Pump(300); Capture(panel,childHwnd,child.Id,output,"04-wheel");
      var row=panel.PointToScreen(new Point(105,150));
      SetCursorPos(row.X,row.Y);
      mouse_event(0x0002,0,0,0,UIntPtr.Zero); mouse_event(0x0004,0,0,0,UIntPtr.Zero);
      Pump(500); Capture(panel,childHwnd,child.Id,output,"05-click-row");
      KeyboardInput(form,panel,childHwnd,child.Id,output);
      child.Refresh(); Console.WriteLine("Argus working-set MiB after 4 captures: "+(child.WorkingSet64/1048576.0).ToString("F1"));
      CloseOwned(child,childHwnd); child.Dispose(); child=null; childHwnd=IntPtr.Zero;
      Assert(!independent.HasExited,"independent Argus instance survived embedded tab close");
      child=Start(exe,embeddedProfile);
      childHwnd=FindWindow(child);
      Assert(childHwnd!=IntPtr.Zero,"closing and reopening produces another owned window");
      var reopenedStyle=GetWindowLongPtr(childHwnd,-16).ToInt64();
      SetWindowLongPtr(childHwnd,-16,new IntPtr((reopenedStyle & ~0x80CF0000L)|0x40000000L));
      SetParent(childHwnd,panel.Handle);
      Assert(GetParent(childHwnd)==panel.Handle,"reopened Argus window reattached to its tab");
      Move(childHwnd,panel); ShowWindow(childHwnd,5); Pump(1000);
      Capture(panel,childHwnd,child.Id,output,"08-reopened");
      CloseOwned(child,childHwnd);
    } finally {
      if(child!=null) {
        if(!child.HasExited) { child.Kill(); child.WaitForExit(5000); }
        child.Dispose();
      }
      if(independent!=null) {
        try { CloseOwned(independent,independentHwnd); }
        finally {
          if(!independent.HasExited) { independent.Kill(); independent.WaitForExit(5000); }
          independent.Dispose();
        }
      }
      if(form!=null) form.Dispose();
      if(originalDpi!=IntPtr.Zero) SetThreadDpiAwarenessContext(originalDpi);
    }
  }
}
'@
$dir=Join-Path $env:RUNNER_TEMP ('argus-poc-' + $Mode)
$artifacts=Join-Path $env:RUNNER_TEMP ('argus-artifacts-' + $Mode)
New-Item -ItemType Directory -Force $dir,$artifacts | Out-Null
if ($env:RUNNER_ARCH -eq 'ARM64') {
  $arch='arm64'
  $hash='b8ade7ec7317ece340038a92fa12fac32d272f2c6bbb7e1ed6c2bc832b884712'
} else {
  $arch='x64'
  $hash='812d1f60254ccd0c14a24a18b55605aa0f109dde2b6a08b99feb15e0d8238a54'
}
$exe=Join-Path $dir 'argus.exe'
try {
  $url="https://github.com/Ray-lea/Argus/releases/download/v0.10.1/Argus_0.10.1_$arch.exe"
  Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $exe
  $actual=(Get-FileHash $exe -Algorithm SHA256).Hash.ToLowerInvariant()
  if($actual -ne $hash) { throw "Wrong Argus SHA-256: $actual" }
  Write-Host "Verified official Argus v0.10.1 $arch SHA-256 $actual"
  Write-Host "Windows PowerShell apartment: $([Threading.Thread]::CurrentThread.GetApartmentState())"
  [ArgusEmbedProbe]::Run($exe,$artifacts,$Mode)
} finally {
  if(Test-Path -LiteralPath $exe) { Remove-Item -LiteralPath $exe -Force }
}
