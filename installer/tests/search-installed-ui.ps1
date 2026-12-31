# Run from smoke-installed.ps1 only, inside its disposable interactive VM.
param(
    [Parameter(Mandatory=$true)][int]$AppId,
    [Parameter(Mandatory=$true)][string]$SearchName,
    [Parameter(Mandatory=$true)][string]$ExpectedFolder,
    [switch]$ExpectElevated
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'This UI test is restricted to CI.' }
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
Add-Type @'
using System;
using System.Text;
using System.Threading;
using System.Runtime.InteropServices;
public static class InstalledMttSmokeWindow {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X,Y; }
    private delegate bool Callback(IntPtr hwnd, IntPtr param);
    [DllImport("user32.dll")] private static extern bool EnumWindows(Callback callback, IntPtr data);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr hwnd,int attribute,out uint value,int size);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] private static extern int GetWindowText(IntPtr hwnd,StringBuilder text,int size);
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hwnd,int command);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd,out Rect rect);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hwnd,IntPtr after,int x,int y,int w,int h,uint flags);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr hwnd,uint flags);
    [DllImport("user32.dll")] private static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] private static extern void mouse_event(uint flags,uint dx,uint dy,int data,UIntPtr extra);
    public static IntPtr Find(uint target) {
        var result=IntPtr.Zero;
        EnumWindows((hwnd,_) => {
            uint pid,cloaked;
            GetWindowThreadProcessId(hwnd,out pid);
            if(pid!=target || !IsWindowVisible(hwnd) ||
               (DwmGetWindowAttribute(hwnd,14,out cloaked,4)==0 && cloaked!=0)) return true;
            var title=new StringBuilder(512);
            GetWindowText(hwnd,title,title.Capacity);
            if(!(title.ToString().Contains("BD Explorer") || title.ToString().Contains("MTT File Manager"))) return true;
            result=hwnd; return false;
        },IntPtr.Zero);
        return result;
    }
    public static bool FocusByClick(IntPtr hwnd) {
        SetWindowPos(hwnd,new IntPtr(-1),0,0,0,0,0x0013);
        Thread.Sleep(700);
        Rect rect;
        if(!GetWindowRect(hwnd,out rect)) return false;
        var p=new Point {X=rect.Left+(rect.Right-rect.Left)*2/3,Y=rect.Top+(rect.Bottom-rect.Top)*2/3};
        if(GetAncestor(WindowFromPoint(p),2)!=hwnd) return false;
        SetCursorPos(p.X,p.Y);
        mouse_event(0x2,0,0,0,UIntPtr.Zero); mouse_event(0x4,0,0,0,UIntPtr.Zero);
        Thread.Sleep(300);
        return GetForegroundWindow()==hwnd;
    }
    [DllImport("kernel32.dll",SetLastError=true)] private static extern IntPtr OpenProcess(uint access,bool inherit,uint pid);
    [DllImport("advapi32.dll",SetLastError=true)] private static extern bool OpenProcessToken(IntPtr process,uint access,out IntPtr token);
    [DllImport("advapi32.dll",SetLastError=true)] private static extern bool GetTokenInformation(IntPtr token,int type,out int info,int length,out int returned);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
    public static bool IsElevated(uint pid) {
        IntPtr process=OpenProcess(0x1000,false,pid), token=IntPtr.Zero;
        if(process==IntPtr.Zero) throw new InvalidOperationException("OpenProcess failed.");
        try {
            int elevation, length;
            if(!OpenProcessToken(process,8,out token) ||
               !GetTokenInformation(token,20,out elevation,4,out length))
                throw new InvalidOperationException("Could not verify target token elevation.");
            return elevation!=0;
        } finally { if(token!=IntPtr.Zero) CloseHandle(token); CloseHandle(process); }
    }
}
'@
$null = [InstalledMttSmokeWindow]::SetThreadDpiAwarenessContext([IntPtr](-4))
$actual = [InstalledMttSmokeWindow]::IsElevated([uint32]$AppId)
if ($actual -ne [bool]$ExpectElevated) { throw "Expected elevated app token: $ExpectElevated; observed: $actual." }
Write-Host "Actual installed app process token is elevated: $actual."
$wnd = [IntPtr]::Zero
for ($attempt=0;$attempt -lt 60;$attempt++) {
    $wnd = [InstalledMttSmokeWindow]::Find([uint32]$AppId)
    if ($wnd -ne [IntPtr]::Zero) { break }
    Start-Sleep -Seconds 1
}
if ($wnd -eq [IntPtr]::Zero) { throw 'The installed app did not display its real root window.' }
$null = [InstalledMttSmokeWindow]::ShowWindowAsync($wnd,3)
$ws = New-Object -ComObject WScript.Shell
$null = $ws.AppActivate($AppId)
$null = [InstalledMttSmokeWindow]::SetForegroundWindow($wnd)
Start-Sleep -Milliseconds 700
if ([InstalledMttSmokeWindow]::GetForegroundWindow() -ne $wnd -and
    -not [InstalledMttSmokeWindow]::FocusByClick($wnd)) {
    throw 'Cannot focus the verified MTT window.'
}
function Keys([string]$Value) {
    if ([InstalledMttSmokeWindow]::GetForegroundWindow() -ne $wnd) { throw 'MTT lost foreground focus; no keys sent.' }
    [Windows.Forms.SendKeys]::SendWait($Value)
}
function Find-Name([string]$Name) {
    $root = [Windows.Automation.AutomationElement]::FromHandle($wnd)
    $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$Name)
    return $root.FindFirst([Windows.Automation.TreeScope]::Descendants,$condition)
}
function Find-Result {
    foreach ($name in @('파일 위치 열기','Show in folder')) {
        $button = Find-Name $name
        if ($button -and -not $button.Current.IsOffscreen -and $button.Current.IsEnabled) { return $true }
    }
    return $false
}
$watch = [Diagnostics.Stopwatch]::StartNew()
$entered = $false
while ($watch.Elapsed.TotalSeconds -lt 240) {
    if ($entered) { Keys '{ESC}'; Start-Sleep -Milliseconds 350 }
    Keys '^+f'; Start-Sleep -Milliseconds 700
    Keys $SearchName; $entered=$true
    for ($n=0;$n -lt 6;$n++) {
        Start-Sleep -Seconds 2
        Keys '{DOWN}'
        Start-Sleep -Milliseconds 250
        if (Find-Result) {
            Keys '{ENTER}'
            # The address field displays the actual navigated folder. The UI
            # and clipboard can complete asynchronously. Re-select the exact
            # address and copy it with a fresh sentinel on each bounded attempt;
            # neither an empty clipboard nor an old address is a pass.
            $exactAddress = $false
            $lastAddress = ''
            for ($attempt = 0; $attempt -lt 6; $attempt++) {
                Start-Sleep -Milliseconds 600
                Keys '^l'
                Start-Sleep -Milliseconds 350
                $sentinel = 'MTT fixture sentinel ' + [guid]::NewGuid().ToString('N')
                Set-Clipboard -Value $sentinel
                Keys '^c'
                for ($poll = 0; $poll -lt 8; $poll++) {
                    Start-Sleep -Milliseconds 150
                    if ([InstalledMttSmokeWindow]::GetForegroundWindow() -ne $wnd) {
                        throw 'MTT lost foreground focus; no clipboard read.'
                    }
                    try { $address = [string](Get-Clipboard -Raw) } catch { $address = '' }
                    if ($address -and $address -ne $sentinel) {
                        $lastAddress = $address.TrimEnd('\')
                        if ($lastAddress -eq $ExpectedFolder.TrimEnd('\')) { $exactAddress = $true }
                        break
                    }
                }
                if ($exactAddress) { break }
            }
            if (-not $exactAddress) {
                throw "Global search did not navigate to the exact fixture folder after bounded address-copy retries. Observed: '$lastAddress'."
            }
            Write-Host ('Built-in Global Search indexed and navigated to unique folder: {0:N1}s' -f $watch.Elapsed.TotalSeconds)
            return
        }
    }
}
throw 'Built-in Global Search did not return its unique NTFS fixture within four minutes.'
