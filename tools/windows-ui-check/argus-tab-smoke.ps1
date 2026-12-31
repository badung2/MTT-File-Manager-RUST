param(
    [Parameter(Mandatory=$true)][string]$Candidate,
    [ValidateSet('picker','preselected','installed')][string]$Mode='picker',
    [string]$BaselineCandidate
)
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'This proof is only for a disposable GitHub Actions runner.' }
Add-Type -AssemblyName System.Drawing,System.Windows.Forms,UIAutomationClient,UIAutomationTypes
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

    public static bool Responds(IntPtr hwnd) {
        IntPtr result;
        return SendMessageTimeout(hwnd,0,IntPtr.Zero,IntPtr.Zero,2,120,out result)!=IntPtr.Zero;
    }
    public static void ClickMainClose(IntPtr hwnd) { ClickMainClose(hwnd,false); }
    public static long ClickMainClose(IntPtr hwnd,bool fast) {
        R client; P origin=new P();
        if(!GetClientRect(hwnd,out client) || !ClientToScreen(hwnd,ref origin))
            throw new InvalidOperationException("No MTT client rectangle.");
        double scale=GetDpiForWindow(hwnd)/96.0;
        int x=origin.X+client.Rt-(int)Math.Round(23*scale), y=origin.Y+(int)Math.Round(18*scale);
        IntPtr target=At(x,y);
        if(GetAncestor(target,2)!=hwnd || Pid(target)!=Pid(hwnd))
            throw new InvalidOperationException("Refusing to click a close button outside the verified MTT root.");
        if(!fast) { Click(x,y); return 0; }
        // A real early click still settles the cursor and holds the mouse
        // long enough for the UI frame to observe it. Report the real release.
        SetCursorPos(x,y);
        System.Threading.Thread.Sleep(100);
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
    public static int VisibleTopLevelCount(uint target) {
        int count=0;
        EnumWindows((hwnd,_) => {
            uint cloak;
            if(Pid(hwnd)==target && IsWindowVisible(hwnd) &&
                !(DwmGetWindowAttribute(hwnd,14,out cloak,4)==0 && cloak!=0)) count++;
            return true;
        },IntPtr.Zero);
        return count;
    }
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
$fixture=New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'mtt-argus-actual-fixture') -Force
$shots=New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'mtt-argus-actual-shots') -Force
Set-Content -LiteralPath (Join-Path $fixture 'synthetic.txt') -Value 'MTT Argus candidate test'
if ($Mode -eq 'installed') {
    $argus=Join-Path (Split-Path -Parent $Candidate) 'argus/Argus.exe'
} else {
    $argus=Join-Path $fixture 'Argus_0.10.1_x64.exe'
    Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/Ray-lea/Argus/releases/download/v0.10.1/Argus_0.10.1_x64.exe' -OutFile $argus
}
if ((Get-FileHash $argus -Algorithm SHA256).Hash -ne '812d1f60254ccd0c14a24a18b55605aa0f109dde2b6a08b99feb15e0d8238a54') {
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
    for ($attempt=0;$attempt -lt 2;$attempt++) {
        $r=[ArgusDesktopProbe]::TrayRect($mttTrayGuid)
        $x=[int](($r.L+$r.Rt)/2); $y=[int](($r.T+$r.B)/2)
        $hit=[ArgusDesktopProbe]::At($x,$y)
        $root=[ArgusDesktopProbe]::GetAncestor($hit,2)
        $bar=[ArgusDesktopProbe]::FindWindow('Shell_TrayWnd',$null)
        $overflow=Find-VisibleTrayOverflow
        if ($root -eq $bar -or ($overflow -and $root -eq $overflow)) { break }
        if ($attempt -ne 0) { throw 'Exact BD Explorer tray rectangle is not visibly inside the tray or overflow.' }
        $button=Find-TrayOverflowButton
        if (-not $button) { throw 'Cannot expose the notification overflow containing BD Explorer.' }
        $button.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
        $null=Wait-Until { Find-VisibleTrayOverflow } 'actual tray overflow visible' 5
    }
    [ArgusDesktopProbe]::SetCursorPos($x,$y) | Out-Null
    Start-Sleep -Milliseconds 150
    [ArgusDesktopProbe]::mouse_event(8,0,0,0,[UIntPtr]::Zero)
    Start-Sleep -Milliseconds 110
    [ArgusDesktopProbe]::mouse_event(16,0,0,0,[UIntPtr]::Zero)
    $menu=Wait-Until {
        $h=[ArgusDesktopProbe]::FindWindow('MTT.FileManager.TrayPopup',$null)
        if ($h -ne [IntPtr]::Zero -and [ArgusDesktopProbe]::Pid($h) -eq $app.Id -and [ArgusDesktopProbe]::IsWindowVisible($h)) { $h }
    } 'actual tray instance menu for the verified MTT PID' 8
    # One disposable MTT instance: its row begins at the source layout's
    # 52 logical pixel header, is 52 pixels high, and has a 36-pixel close
    # area at the right. Confirm actual popup hit/ownership before clicking.
    $rect=Rect $menu
    $scale=[ArgusDesktopProbe]::GetDpiForWindow($menu)/96.0
    $x=[int]($rect.Rt-18*$scale); $y=[int]($rect.T+78*$scale)
    $at=[ArgusDesktopProbe]::At($x,$y)
    if ([ArgusDesktopProbe]::GetAncestor($at,2) -ne $menu -or [ArgusDesktopProbe]::Pid($at) -ne $app.Id) {
        throw 'Refusing to click tray instance Exit outside the exact MTT menu.'
    }
    [ArgusDesktopProbe]::Click($x,$y)
    $null=Wait-Until { -not [ArgusDesktopProbe]::IsWindowVisible($menu) } 'tray instance close command consumed' 5
}
function Observe-Close([string]$Path,[long]$ReleaseTicks,[IntPtr]$OwnedWindow,[uint32]$OwnedPid) {
    $timer=[Diagnostics.Stopwatch]::StartNew()
    $hiddenTicks=0L
    while ($timer.Elapsed.TotalSeconds -lt 12) {
        $rootVisible=[ArgusDesktopProbe]::IsWindowVisible($hwnd)
        $ownedVisible=$OwnedWindow -ne [IntPtr]::Zero -and [ArgusDesktopProbe]::IsWindowVisible($OwnedWindow)
        $ownedPopupCount=if ($OwnedPid) { [ArgusDesktopProbe]::VisibleTopLevelCount($OwnedPid) } else { 0 }
        if (-not $hiddenTicks -and -not $rootVisible -and -not $ownedVisible -and
            [ArgusDesktopProbe]::VisibleTopLevelCount([uint32]$app.Id) -eq 0 -and $ownedPopupCount -eq 0) {
            $hiddenTicks=[Diagnostics.Stopwatch]::GetTimestamp()
        }
        if ($hiddenTicks -and $app.HasExited) { break }
        Start-Sleep -Milliseconds 15
    }
    if (-not $hiddenTicks) { throw "$Path did not conceal the actual main/owned windows." }
    if (-not $app.HasExited) { throw "$Path did not exit within 12 seconds." }
    $exitedTicks=[Diagnostics.Stopwatch]::GetTimestamp()
    $hideMs=[Math]::Round(($hiddenTicks-$ReleaseTicks)*1000.0/[Diagnostics.Stopwatch]::Frequency,1)
    $exitMs=[Math]::Round(($exitedTicks-$ReleaseTicks)*1000.0/[Diagnostics.Stopwatch]::Frequency,1)
    $telemetry.close_proof+= [ordered]@{
        path=$Path; mouseReleaseToAllWindowsHidden_ms=$hideMs; mouseReleaseToMttExit_ms=$exitMs
        note='Observed upper bounds from real mouse release, 15 ms polling; windows hidden or destroyed; only exact owned PIDs counted.'
    }
    Write-Telemetry
    Write-Host "$Path native windows hidden $hideMs ms; MTT exit observed $exitMs ms."
    if ($hideMs -gt 500) { throw "$Path visual close exceeded the 500 ms bound ($hideMs ms)." }
}
function Assert-ResidentHide([long]$ReleaseTicks,[IntPtr]$Child,[uint32]$ChildPid) {
    $timer=[Diagnostics.Stopwatch]::StartNew()
    do {
        if ($app.HasExited -or -not (Get-Process -Id $ChildPid -ErrorAction SilentlyContinue)) {
            throw 'Resident X exited the existing main or owned Argus process.'
        }
        if (-not [ArgusDesktopProbe]::IsWindowVisible($hwnd) -and
            -not [ArgusDesktopProbe]::IsWindowVisible($Child) -and
            [ArgusDesktopProbe]::VisibleTopLevelCount([uint32]$app.Id) -eq 0 -and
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
function Open-Argus {
    Click-Name 'New tab' 418 18
    Start-Sleep -Milliseconds 700
    Capture '01-plus-menu'
    # Require the actual menu element, not a fixed coordinate that may
    # change with the number of Explorer tabs. A single human-like click
    # must consume the popup and open the tab.
    Click-Name 'Task Manager' -MeasureRelease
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
        $start=[Diagnostics.Stopwatch]::StartNew()
        $standalone=Start-Process -FilePath $argus -ArgumentList @('--identifier',$identifier,'--opaque-window') -WorkingDirectory (Split-Path $argus) -PassThru
        $null=Wait-Until { [ArgusDesktopProbe]::VisibleStandaloneArgus([uint32]$standalone.Id) } 'standalone Argus visible main window'
        $telemetry.timings_ms.argus_standalone_visible=$start.ElapsedMilliseconds
        Write-Telemetry
        Write-Host "Baseline fresh-process launch to visible standalone HWND: $($start.ElapsedMilliseconds) ms"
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
        Start-Sleep -Seconds 2
        Measure-OwnedIdle 'mtt_argus_tab_open_idle' $app.Id $argusId
    }

    $view=Rect $child
    [ArgusDesktopProbe]::Click([int](($view.L+$view.Rt)/2),[int]($view.T+23))
    [Windows.Forms.SendKeys]::SendWait('^f')
    [Windows.Forms.SendKeys]::SendWait('explorer')
    Start-Sleep -Milliseconds 600
    Capture '03-mtt-argus-type'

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
        $release=[ArgusDesktopProbe]::ClickMainClose($hwnd,$true)
        Observe-Close 'actual-main-X-visible-Argus' $release $child $id3
        if (-not $owned.WaitForExit(10000)) { throw 'Owned Argus survived actual MTT top-right X.' }
        if ($externalFixture.Process.HasExited) { throw 'MTT X also stopped unrelated standalone Argus.' }
        Verify-TrayWithControl 'visible-tab-after-X' $ownedGuid $externalFixture.Guid
        $telemetry.close_proof+= [ordered]@{ path='actual-main-X-visible-Argus'; ownedExited=$true; externalAlive=$true }
        Write-Telemetry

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

        # Fresh/missing preference is resident ON; older explicitly saved OFF
        # was covered by the earlier true-exit cases. Keep the exact installed
        # executable and independently running Argus positive control.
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
        Ensure-Foreground
        Open-Argus
        $child=Wait-Until { Probe-Child } 'default resident real visible Argus tab' 12
        if ([ArgusDesktopProbe]::Pid($child) -ne $owned.Id) { throw 'Default resident tab started another Argus.' }
        Capture '12-default-resident-before-X'
        $release=[ArgusDesktopProbe]::ClickMainClose($hwnd,$true)
        $hiddenMs=Assert-ResidentHide $release $child $owned.Id
        Assert-NoOwnedTray 'resident-hidden-X' $ownedGuid
        $null=Wait-Until { [ArgusDesktopProbe]::TrayResult([Guid]'664bb25c-9eef-47ef-9459-15ad93815cd8') -eq 0 } 'resident product tray icon'
        $sameMain=$app.Id;$sameChild=$owned.Id
        $reopenMs=Reopen-Resident $sameChild
        $visible=Wait-Until { Probe-Child } 'same prepared Argus tab visible after resident reopen' 10
        if ([ArgusDesktopProbe]::Pid($visible) -ne $sameChild) { throw 'Resident reopen did not preserve the selected Task Manager.' }
        Ensure-Foreground
        Capture '13-default-resident-same-process-reopen'
        $telemetry.resident_proof+= [ordered]@{stage='missing-preference-default-on'; mainPid=$sameMain; argusPid=$sameChild; mouseReleaseToHide_ms=$hiddenMs; relaunchToVisible_ms=$reopenMs; sameMainAndArgus=$true; noDuplicate=$true}
        Write-Telemetry
        $release=[ArgusDesktopProbe]::ClickMainClose($hwnd,$true)
        $null=Assert-ResidentHide $release $visible $sameChild
        Invoke-ExactMttTrayExit
        if (-not $app.WaitForExit(12000) -or -not $owned.WaitForExit(10000)) { throw 'Explicit resident tray Exit did not terminate main and owned Argus.' }
        Verify-TrayWithControl 'resident-explicit-tray-exit' $ownedGuid $externalFixture.Guid
        $telemetry.resident_proof+= [ordered]@{stage='resident-tray-exit'; mainExited=$true; ownedArgusExited=$true; externalArgusAlive=(-not $externalFixture.Process.HasExited)}
        Write-Telemetry

        # Invoke the installed scheduler's exact command line as a real process.
        # This tests runtime logon behavior, not a simulated Windows logon event.
        $app=Start-Process -FilePath $Candidate -ArgumentList '--resident-startup' -WorkingDirectory (Split-Path $Candidate) -PassThru
        $watch=[Diagnostics.Stopwatch]::StartNew();$hwnd=[IntPtr]::Zero;$hidden=[IntPtr]::Zero;$samples=0
        do {
            if ($app.HasExited) { throw 'Protected resident-startup command unexpectedly exited.' }
            $samples++
            if ([ArgusDesktopProbe]::VisibleTopLevelCount([uint32]$app.Id) -ne 0 -or
                [ArgusDesktopProbe]::Pid([ArgusDesktopProbe]::GetForegroundWindow()) -eq $app.Id) {
                throw 'Logon startup exposed a window or stole keyboard focus.'
            }
            $hwnd=[ArgusDesktopProbe]::FindMttAny([uint32]$app.Id)
            if ($hwnd -ne [IntPtr]::Zero) { $hidden=[ArgusDesktopProbe]::EmbeddedArgus($hwnd) }
            if ($hidden -ne [IntPtr]::Zero) { break }
            Start-Sleep -Milliseconds 25
        } while ($watch.Elapsed.TotalSeconds -lt 65)
        if ($hidden -eq [IntPtr]::Zero) { throw 'Hidden logon startup did not prepare a real embedded Argus HWND.' }
        $owned=Get-Process -Id ([ArgusDesktopProbe]::Pid($hidden));$ownedGuid=Get-OwnedArgusGuid $owned.Id
        if ([ArgusDesktopProbe]::IsWindowVisible($hwnd) -or [ArgusDesktopProbe]::IsWindowVisible($hidden) -or
            [ArgusDesktopProbe]::VisibleTopLevelCount([uint32]$owned.Id) -ne 0) { throw 'Prepared hidden logon app exposed its window.' }
        Assert-NoOwnedTray 'logon-hidden-prewarm' $ownedGuid
        $telemetry.resident_proof+= [ordered]@{stage='real-installed-resident-startup-command'; mainPid=$app.Id; argusPid=$owned.Id; startupToPrepared_ms=$watch.ElapsedMilliseconds; samples=$samples; visibleOrForegroundSamples=0; sampling='observed at approximately 25 ms, not an actual Windows sign-out/sign-in'}
        $reopenMs=Reopen-Resident $owned.Id
        Ensure-Foreground
        Capture '14-logon-resident-manual-reopen'
        $telemetry.resident_proof+= [ordered]@{stage='logon-resident-reopen'; relaunchToVisible_ms=$reopenMs; sameMainAndArgus=$true; noDuplicate=$true}
        Write-Telemetry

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
        Capture '16-resident-setting-off'
        [Windows.Forms.SendKeys]::SendWait('{ESC}')
        $null=Wait-Until { -not (Find-Name 'Search settings') } 'settings dismissed before true X' 8
        Ensure-Foreground
        $release=[ArgusDesktopProbe]::ClickMainClose($hwnd,$true)
        Observe-Close 'resident-toggle-off-actual-main-X' $release $hidden $owned.Id
        if (-not $owned.WaitForExit(10000)) { throw 'Actual OFF X left the owned Argus running.' }
        Verify-TrayWithControl 'resident-toggle-off-exit' $ownedGuid $externalFixture.Guid
        $telemetry.resident_proof+= [ordered]@{stage='actual-settings-off-and-X'; savedPreference='false'; mainExited=$true; ownedArgusExited=$true; externalArgusAlive=(-not $externalFixture.Process.HasExited)}
        Write-Telemetry
        Write-Host 'PASS default resident X hides both surfaces; same-instance reopen; tray Exit; hidden protected logon startup; actual settings OFF exits both owned processes.'

    } else {
        $null=$app.CloseMainWindow()
        $null=Wait-Until { -not (Get-Process -Id $id3 -ErrorAction SilentlyContinue) } 'WM_CLOSE also closes the only owned child'
        Write-Host 'PASS WM_CLOSE cleans the manually picked Argus'
    }
} catch {
    if ($hwnd) { try { Capture 'failed-stage' } catch {} }
    throw
} finally {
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

