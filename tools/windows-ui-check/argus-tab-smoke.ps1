param([Parameter(Mandatory=$true)][string]$Candidate, [ValidateSet('picker','preselected','installed')][string]$Mode='picker')
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'This proof is only for a disposable GitHub Actions runner.' }
Add-Type -AssemblyName System.Drawing,System.Windows.Forms,UIAutomationClient,UIAutomationTypes
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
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
    public static IntPtr FindMtt(uint wanted) {
        IntPtr found=IntPtr.Zero;
        EnumWindows((hwnd,_) => {
            uint cloak;
            var title=new StringBuilder(256);
            GetWindowText(hwnd,title,title.Capacity);
            if(Pid(hwnd)!=wanted || !IsWindowVisible(hwnd) || !title.ToString().Contains("MTT File Manager")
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
        ("minimize_to_tray","false"),("window_is_maximized","false"),("window_width","900"),("window_height","660")])
    if os.environ["MTT_ARGUS_TEST_MODE"]=="preselected":
        db.execute("INSERT INTO user_preferences VALUES (?,?)",("argus_portable_executable",os.environ["MTT_ARGUS_TEST_SOURCE"]))
'@ | python -
if ($LASTEXITCODE) { throw 'Fixture preferences failed' }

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
function Click-Client([int]$X,[int]$Y,[switch]$Fast) {
    $r=Rect $hwnd
    $sx=$r.L+$X; $sy=$r.T+$Y
    $at=[ArgusDesktopProbe]::At($sx,$sy)
    if ([ArgusDesktopProbe]::GetAncestor($at,2) -ne $hwnd) {
        throw "Refuse to click outside visible MTT at relative $X,$Y"
    }
    if ($Fast) { [ArgusDesktopProbe]::Click($sx,$sy,0,30,0) }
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
function Click-Name([string]$Name,[int]$X=-1,[int]$Y=-1,[switch]$Fast) {
    try {
        $control=Wait-Until { Find-Name $Name } "UI element $Name" 3
    } catch {
        if ($X -ge 0 -and $Y -ge 0) {
            Write-Host "UIA did not expose $Name; using calibrated relative click $X,$Y"
            Click-Client $X $Y -Fast:$Fast
            return
        }
        throw
    }
    $r=$control.Current.BoundingRectangle
    if ($r.Width -lt 2 -or $r.Height -lt 2) { throw "No click bounds for $Name" }
    $frame=Rect $hwnd
    Click-Client ([int]($r.Left+$r.Width/2-$frame.L)) ([int]($r.Top+$r.Height/2-$frame.T)) -Fast:$Fast
}
function Probe-Child {
    $r=Rect $hwnd
    $p=[ArgusDesktopProbe]::At([int](($r.L+$r.Rt)/2),[int](($r.T+$r.B)/2))
    $id=[ArgusDesktopProbe]::Pid($p)
    if ($id -eq $app.Id -or [ArgusDesktopProbe]::GetAncestor($p,2) -ne $hwnd) { return }
    $process=Get-Process -Id $id -ErrorAction SilentlyContinue
    if ($process.ProcessName -eq 'argus') { $p }
}
function Open-Argus {
    Click-Name 'New tab' 418 18
    Start-Sleep -Milliseconds 700
    Capture '01-plus-menu'
    $script:argusClickWatch=[Diagnostics.Stopwatch]::StartNew()
    Click-Name 'Task Manager' 460 70 -Fast
}
if ($Mode -eq 'installed') {
    # Same exact executable and opaque renderer, with a new standalone profile.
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
        Write-Host "Baseline cold launch to visible standalone HWND: $($start.ElapsedMilliseconds) ms"
    } finally {
        $env:APPDATA=$oldRoaming; $env:LOCALAPPDATA=$oldLocal
        if ($standalone -and -not $standalone.HasExited) {
            $null=$standalone.CloseMainWindow()
            if (-not $standalone.WaitForExit(4000)) { $standalone.Kill(); $standalone.WaitForExit() }
        }
    }
}
$startupWatch=[Diagnostics.Stopwatch]::StartNew()
$app=Start-Process -FilePath $Candidate -ArgumentList @('--open-folder',('"' + $fixture.FullName + '"')) -WorkingDirectory (Split-Path $Candidate) -PassThru
try {
    $hwnd=Wait-Until {
        $h=[ArgusDesktopProbe]::FindMtt([uint32]$app.Id)
        if ($h -ne [IntPtr]::Zero) { $h }
    } 'visible MTT main window' 55
    Write-Host "MTT was visible before opening Argus: $($startupWatch.ElapsedMilliseconds) ms"
    if ($Mode -eq 'installed') {
        $prepared=Wait-Until { [ArgusDesktopProbe]::EmbeddedArgus($hwnd) } 'Argus prewarmed under MTT before any click' 20
        $preparedId=[ArgusDesktopProbe]::Pid($prepared)
        if ([ArgusDesktopProbe]::IsWindowVisible($prepared)) { throw 'Prewarm unexpectedly showed its UI.' }
        if ([ArgusDesktopProbe]::VisibleStandaloneArgus($preparedId) -ne [IntPtr]::Zero) { throw 'An external Argus desktop window appeared.' }
        if ([ArgusDesktopProbe]::FindPicker([uint32]$app.Id) -ne [IntPtr]::Zero) { throw 'Installed MTT opened a file picker during startup.' }
        Write-Host "Argus attached but not visible: $($startupWatch.ElapsedMilliseconds) ms after MTT launch"
        $idle=[Diagnostics.Stopwatch]::StartNew()
        $first=Get-Process -Id $preparedId
        $beforeCpu=$first.TotalProcessorTime.TotalMilliseconds
        Start-Sleep -Seconds 2
        $second=Get-Process -Id $preparedId
        $cpu=($second.TotalProcessorTime.TotalMilliseconds-$beforeCpu)*100/$idle.ElapsedMilliseconds
        Write-Host ('Hidden Argus working set {0:N1} MiB; private bytes {1:N1} MiB; avg {2:N1}% of one core over {3} ms' -f ($second.WorkingSet64/1MB),($second.PrivateMemorySize64/1MB),$cpu,$idle.ElapsedMilliseconds)
    }
    [ArgusDesktopProbe]::ShowWindowAsync($hwnd,3) | Out-Null
    Start-Sleep -Milliseconds 700
    [ArgusDesktopProbe]::SetWindowPos($hwnd,[IntPtr](-1),0,0,0,0,0x0013) | Out-Null
    Ensure-Foreground
    [ArgusDesktopProbe]::SetWindowPos($hwnd,[IntPtr](-2),0,0,0,0,0x0013) | Out-Null
    Start-Sleep -Seconds 2
    Write-Host "Actual MTT DPI: $([ArgusDesktopProbe]::GetDpiForWindow($hwnd))"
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
    $child=Wait-Until { Probe-Child } 'Argus is visible and parented under MTT' 25
    Write-Host "PASS real Argus HWND ancestry and owner; child DPI $([ArgusDesktopProbe]::GetDpiForWindow($child))"
    $clickMs=$argusClickWatch.ElapsedMilliseconds
    Capture '02-mtt-first-argus'
    $argusId=[ArgusDesktopProbe]::Pid($child)
    if ($Mode -eq 'installed') {
        if ($argusId -ne $preparedId) { throw 'Click did not reuse the prepared instance.' }
        if ([ArgusDesktopProbe]::FindPicker([uint32]$app.Id) -ne [IntPtr]::Zero) { throw 'Installed MTT opened a file picker.' }
        Write-Host "Menu select to embedded child visible: $clickMs ms"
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
        if (-not (Get-Process -Id $argusId -ErrorAction SilentlyContinue)) { throw 'Closing the bundled tab stopped its prewarmed process.' }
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
    $null=$app.CloseMainWindow()
    $null=Wait-Until { -not (Get-Process -Id $id3 -ErrorAction SilentlyContinue) } 'closing MTT also closes the only owned child'
    Write-Host 'PASS closing MTT cleans its embedded Argus'
} catch {
    if ($hwnd) { try { Capture 'failed-stage' } catch {} }
    throw
} finally {
    if (-not $app.HasExited) {
        $null=$app.CloseMainWindow()
        if (-not $app.WaitForExit(3500)) { $app.Kill() }
    }
    if ($Mode -ne 'installed') { Remove-Item -LiteralPath $argus -Force -ErrorAction SilentlyContinue }
}

