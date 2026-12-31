# Exercise only a throw-away GitHub-hosted runner. Do not run on a workstation.
# This probe does not install a launcher or redirect Task Manager to another process.
$ErrorActionPreference = 'Stop'
$hosted = $env:RUNNER_ENVIRONMENT -eq 'github-hosted' -or (
    [string]::IsNullOrEmpty($env:RUNNER_ENVIRONMENT) -and $env:ImageOS -like 'win25*' -and
    -not [string]::IsNullOrEmpty($env:ImageVersion)
)
Write-Output ('Hosted image: {0}; runner environment: {1}; arch: {2}; repo: {3}; ref: {4}' -f
    $env:ImageOS, $env:RUNNER_ENVIRONMENT, $env:RUNNER_ARCH, $env:GITHUB_REPOSITORY, $env:GITHUB_REF)
if ($env:GITHUB_ACTIONS -ne 'true' -or -not $hosted -or
    $env:GITHUB_REPOSITORY -ne 'badung2/MTT-File-Manager-RUST' -or
    $env:GITHUB_REF -ne 'refs/heads/magi/20261231-taskmgr-toggle' -or
    -not [Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
    throw 'This probe is restricted to the disposable hosted Windows x64 review job.'
}
$who = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $who.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'The hosted runner did not supply an administrative desktop.'
}

Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class ProbeInput {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string name);
    [DllImport("user32.dll")] public static extern bool SetPhysicalCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extra);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    public static void Click(int x, int y, bool right) {
        SetPhysicalCursorPos(x, y);
        System.Threading.Thread.Sleep(80);
        mouse_event(right ? 8u : 2u, 0, 0, 0, UIntPtr.Zero);
        mouse_event(right ? 16u : 4u, 0, 0, 0, UIntPtr.Zero);
    }
    public static void PressTaskManager() {
        keybd_event(0x11, 0, 0, UIntPtr.Zero);
        keybd_event(0x10, 0, 0, UIntPtr.Zero);
        Press(0x1B);
        keybd_event(0x10, 0, 2, UIntPtr.Zero);
        keybd_event(0x11, 0, 2, UIntPtr.Zero);
    }
    public static void Press(byte vk) {
        keybd_event(vk, 0, 0, UIntPtr.Zero);
        keybd_event(vk, 0, 2, UIntPtr.Zero);
    }
}
'@

$sessionId = (Get-Process -Id $PID).SessionId
function Find-NativeTaskManager {
    @(Get-Process -Name Taskmgr -ErrorAction SilentlyContinue | Where-Object SessionId -eq $sessionId)
}
function Wait-NativeTaskManager([int]$Milliseconds) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.ElapsedMilliseconds -lt $Milliseconds) {
        if (@(Find-NativeTaskManager).Count -gt 0) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return $false
}
function Close-NativeTaskManager {
    foreach ($proc in (Find-NativeTaskManager)) {
        if (-not $proc.CloseMainWindow() -or -not $proc.WaitForExit(3000)) {
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        }
    }
}
function Invoke-TaskbarItem {
    $handle = [ProbeInput]::FindWindow('Shell_TrayWnd', $null)
    if ($handle -eq [IntPtr]::Zero) { return $false }
    [void][ProbeInput]::SetThreadDpiAwarenessContext([IntPtr](-4))
    $bar = [System.Windows.Automation.AutomationElement]::FromHandle($handle)
    $bounds = $bar.Current.BoundingRectangle
    if ($bounds.Width -lt 400 -or $bounds.Height -lt 20) { return $false }
    $type = [System.Windows.Automation.AutomationElement]::ControlTypeProperty
    $name = [System.Windows.Automation.AutomationElement]::NameProperty
    $menuType = [System.Windows.Automation.PropertyCondition]::new($type, [System.Windows.Automation.ControlType]::MenuItem)
    $menuName = [System.Windows.Automation.PropertyCondition]::new($name, 'Task Manager')
    $itemCondition = [System.Windows.Automation.AndCondition]::new($menuType, $menuName)
    $root = [System.Windows.Automation.AutomationElement]::RootElement
    foreach ($relativeX in @(0.72,0.64,0.58,0.82,0.42,0.34)) {
        [ProbeInput]::Click([int]($bounds.Left + $relativeX * $bounds.Width), [int]($bounds.Top + $bounds.Height / 2), $true)
        Start-Sleep -Milliseconds 300
        foreach ($window in $root.FindAll('Children', [System.Windows.Automation.Condition]::TrueCondition)) {
            if ($window.Current.ProcessId -ne $bar.Current.ProcessId) { continue }
            $item = $window.FindFirst('Descendants', $itemCondition)
            if ($null -eq $item -or $item.Current.IsOffscreen) { continue }
            $position = $item.Current.BoundingRectangle
            if ($position.Width -lt 1 -or $position.Height -lt 1) { continue }
            $point = $item.GetClickablePoint()
            $elementAtPoint = [System.Windows.Automation.AutomationElement]::FromPoint($point)
            if ($elementAtPoint.Current.Name -ne 'Task Manager') { continue }
            [ProbeInput]::Click([int]$point.X, [int]$point.Y, $false)
            return $true
        }
        [ProbeInput]::Press(0x1B)
    }
    return $false
}

$report = [ordered]@{ windows = [Environment]::OSVersion.Version.ToString(); arch = $env:RUNNER_ARCH }
$systemTaskManager = Join-Path ([Environment]::SystemDirectory) 'Taskmgr.exe'
$ifeoParent = 'SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options'
$registry = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
$parent = $registry.OpenSubKey($ifeoParent, $true)
if ($null -eq $parent) { throw 'IFEO testing key unavailable.' }

if (@(Find-NativeTaskManager).Count -ne 0) { throw 'Existing local Task Manager found. Leave it alone.' }
$entry = $parent.OpenSubKey('taskmgr.exe', $true)
$entryExisted = $null -ne $entry
if ($entryExisted -and ($entry.GetValueNames() -contains 'Debugger' -or $entry.GetSubKeyNames().Count -ne 0)) {
    $entry.Dispose()
    throw 'Existing Task Manager override found. Leave it alone.'
}

$expected = '"' + (Join-Path $env:ProgramFiles ('MTT Probe ' + [Guid]::NewGuid().ToString('N') + '\MissingLauncher.exe')) + '"'
try {
    Start-Process -FilePath $systemTaskManager
    $report.native_before = Wait-NativeTaskManager 5000
    Close-NativeTaskManager
    if (-not $report.native_before) { throw 'Baseline Task Manager could not start.' }
    $report.menu_clicked_before = Invoke-TaskbarItem
    if ($report.menu_clicked_before) {
        $report.menu_native_before = Wait-NativeTaskManager 5000
        Close-NativeTaskManager
    }
    [ProbeInput]::PressTaskManager()
    $report.shortcut_native_before = Wait-NativeTaskManager 5000
    Close-NativeTaskManager

    if (-not $entryExisted) { $entry = $parent.CreateSubKey('taskmgr.exe') }
    if ($entry.GetValueNames() -contains 'Debugger') { throw 'Unexpected Task Manager override appeared.' }
    $entry.SetValue('Debugger', $expected, 'String')
    try {
        Start-Process -FilePath $systemTaskManager
        $report.native_missing_launcher = Wait-NativeTaskManager 2500
    } catch {
        $report.native_missing_launcher = $false
        $report.native_launch_error = $_.Exception.Message
    }
    Close-NativeTaskManager
    $report.menu_clicked_missing = Invoke-TaskbarItem
    if ($report.menu_clicked_missing) {
        $report.menu_native_missing_launcher = Wait-NativeTaskManager 2500
        [ProbeInput]::Press(0x1B)
        Close-NativeTaskManager
    }
    [ProbeInput]::PressTaskManager()
    $report.shortcut_native_missing_launcher = Wait-NativeTaskManager 2500
    [ProbeInput]::Press(0x1B)
    Close-NativeTaskManager
} finally {
    if ($null -ne $entry) {
        if ($entry.GetValue('Debugger') -ceq $expected) {
            $entry.DeleteValue('Debugger', $false)
        }
        $empty = $entry.GetValueNames().Count -eq 0 -and $entry.GetSubKeyNames().Count -eq 0
        $report.debugger_restored = $entry.GetValueNames() -notcontains 'Debugger'
        $entry.Dispose()
        if (-not $entryExisted -and $empty) { $parent.DeleteSubKey('taskmgr.exe', $false) }
    }
    $parent.Dispose()
    $registry.Dispose()
    $report | ConvertTo-Json | Write-Output
}

Start-Process -FilePath $systemTaskManager
$report.native_after = Wait-NativeTaskManager 5000
Close-NativeTaskManager
$report.menu_clicked_after = Invoke-TaskbarItem
if ($report.menu_clicked_after) {
    $report.menu_native_after = Wait-NativeTaskManager 5000
    Close-NativeTaskManager
}
[ProbeInput]::PressTaskManager()
$report.shortcut_native_after = Wait-NativeTaskManager 5000
Close-NativeTaskManager
$report | ConvertTo-Json | Write-Output

if (-not $report.debugger_restored -or -not $report.native_after) {
    throw 'The disposable runner did not restore native Task Manager.'
}
if ($report.native_missing_launcher -or $report.menu_native_missing_launcher -or $report.shortcut_native_missing_launcher) {
    throw 'Native fallback was observed. Investigate how Windows handled the test before deciding.'
}
