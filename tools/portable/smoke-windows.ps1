param(
    [Parameter(Mandatory=$true)][string]$Launcher,
    [Parameter(Mandatory=$true)][string]$Manifest,
    [switch]$LaunchApp
)
$ErrorActionPreference = 'Stop'
$launcher = (Resolve-Path -LiteralPath $Launcher).Path
$manifestLines = @(Get-Content -LiteralPath $Manifest)
$archiveHash = $manifestLines[1].Split([char]9)[0]
$payloadNames = @($manifestLines[2..($manifestLines.Count-1)] | ForEach-Object { $_.Split([char]9)[2] })
if ('BDExplorer.exe' -cnotin $payloadNames -or 'BDExplorerSearchService.exe' -cnotin $payloadNames -or
    'mtt-file-manager.exe' -in $payloadNames -or 'mtt-search-service.exe' -in $payloadNames) {
    throw 'Portable payload executable branding is inconsistent.'
}
$cacheRoot = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'MTT-File-Manager-Portable-Admin'
$cache = Join-Path $cacheRoot ('app-' + $archiveHash)
if (Test-Path -LiteralPath $cache) { throw 'Smoke test requires untouched payload cache' }

$linkPath = [IO.Path]::ChangeExtension($launcher, '.lnk')
if (Test-Path -LiteralPath $linkPath) { throw 'Smoke test requires no preexisting shortcut' }
$shortcutError = Join-Path $env:TEMP ('mtt-shortcut-' + [Guid]::NewGuid().ToString('N') + '.txt')
$shortcutProcess = Start-Process -FilePath $launcher -ArgumentList '--create-shortcut' -PassThru -RedirectStandardError $shortcutError
if (-not $shortcutProcess.WaitForExit(15000)) {
    Stop-Process -Id $shortcutProcess.Id -Force
    throw 'Portable shortcut creator timed out'
}
if ($shortcutProcess.ExitCode -ne 0) {
    throw "Portable shortcut creator exit $($shortcutProcess.ExitCode): $(Get-Content -LiteralPath $shortcutError -Raw)"
}
Remove-Item -LiteralPath $shortcutError
if (-not (Test-Path -LiteralPath $linkPath -PathType Leaf)) { throw "Portable shortcut was not created: $linkPath" }
if (Test-Path -LiteralPath $cache) { throw 'Shortcut creation unexpectedly extracted the app' }
Write-Host 'Shortcut created and its target, working directory and local Explorer icon verified by native ShellLink readback.'

function Verify-Only([int]$Expected) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $stderr = Join-Path $env:TEMP ('mtt-portable-verify-' + [Guid]::NewGuid().ToString('N') + '.txt')
    try {
        $proc = Start-Process -FilePath $launcher -ArgumentList '--portable-verify-only' -PassThru -RedirectStandardError $stderr
        if (-not $proc.WaitForExit(240000)) { Stop-Process -Id $proc.Id -Force; throw 'Verifier timed out' }
        $watch.Stop()
        if ($proc.ExitCode -ne $Expected) {
            $diagnostic = Get-Content -LiteralPath $stderr -Raw
            throw "Verifier exit $($proc.ExitCode) != $Expected. $diagnostic"
        }
        $watch.Elapsed.TotalSeconds
    } finally {
        if (Test-Path -LiteralPath $stderr) { Remove-Item -LiteralPath $stderr -Force }
    }
}
$cold = Verify-Only 0
$warm = Verify-Only 0
Write-Host ('Cold extract+verify: {0:N3}s; cached verify: {1:N3}s' -f $cold,$warm)
$expectedCount = $manifestLines.Count - 2
$actualCount = @(Get-ChildItem -LiteralPath $cache -Recurse -File -Force).Count
if ($expectedCount -ne $actualCount) { throw 'Cache file count mismatch' }
foreach ($line in $manifestLines[2..($manifestLines.Count-1)]) {
    $digest,$size,$relative = $line.Split([char[]]@([char]9),3)
    $path = Join-Path $cache ($relative.Replace('/','\'))
    if ((Get-Item -LiteralPath $path).Length -ne [long]$size) { throw "Size mismatch: $relative" }
    if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $digest) { throw "Hash mismatch: $relative" }
}
Write-Host "All $actualCount manifest files hash-verified."
$license = Join-Path $cache 'NOTICE'
$original = [IO.File]::ReadAllBytes($license)
try {
    [IO.File]::AppendAllText($license,'tamper')
    $tamper = Verify-Only 1
    Write-Host ('Tampered notice rejected: {0:N3}s' -f $tamper)
} finally { [IO.File]::WriteAllBytes($license,$original) }
$unexpected = Join-Path $cache 'untrusted-extra.txt'
try {
    Set-Content -LiteralPath $unexpected -Value 'fixture'
    $extra = Verify-Only 1
    Write-Host ('Unexpected cached file rejected: {0:N3}s' -f $extra)
} finally { Remove-Item -LiteralPath $unexpected -Force }
# Verify a directory reparse point is rejected, not followed.
$junction = Join-Path $cache 'untrusted-junction'
try {
    $null = New-Item -ItemType Junction -Path $junction -Target $env:TEMP
    $reparse = Verify-Only 1
    Write-Host ('Cache reparse point rejected: {0:N3}s' -f $reparse)
} finally {
    if ([IO.Directory]::Exists($junction)) { [IO.Directory]::Delete($junction) }
}
$repaired = Verify-Only 0
Write-Host ('Restored valid fixture verified: {0:N3}s' -f $repaired)
if ($LaunchApp) {
    # In the disposable CI VM, this independent icon/cache fixture closes
    # the application rather than testing resident mode. Never edit a live
    # user's portable profile when they run a local smoke command.
    if ($env:GITHUB_ACTIONS -eq 'true' -and $env:RUNNER_TEMP) {
        $env:BD_PORTABLE_EXIT_PROFILE=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager/state/app_state.db'
        $seedExit=@'
import os,sqlite3
from pathlib import Path
p=Path(os.environ['BD_PORTABLE_EXIT_PROFILE']);p.parent.mkdir(parents=True,exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute('CREATE TABLE IF NOT EXISTS user_preferences (key TEXT PRIMARY KEY, value TEXT)')
    db.execute("INSERT OR REPLACE INTO user_preferences VALUES ('minimize_to_tray','false')")
'@
        $seedExit | & python.exe '-'
        if ($LASTEXITCODE) { throw 'Could not seed disposable portable exit-mode fixture.' }
    }
    Add-Type -AssemblyName System.Drawing
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class MttWindowIcons
{
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern int GetSystemMetricsForDpi(int metric, uint dpi);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr icon);
    [DllImport("user32.dll", EntryPoint="SendMessageW")]
    public static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr kind, IntPtr dpi);
    private delegate bool EnumWindowCallback(IntPtr hwnd, IntPtr data);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowCallback callback, IntPtr data);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr hwnd, int attribute, out uint value, int size);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] private static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int size);
    [DllImport("user32.dll", EntryPoint="SendMessageTimeoutW", SetLastError=true)]
    private static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam, uint flags, uint timeout, out IntPtr result);

    public static IntPtr FindVisibleMainWindow(uint target) {
        var result = IntPtr.Zero;
        EnumWindows((hwnd, _) => {
            uint pid, cloaked;
            GetWindowThreadProcessId(hwnd, out pid);
            if (pid != target || !IsWindowVisible(hwnd) ||
                (DwmGetWindowAttribute(hwnd, 14, out cloaked, 4) == 0 && cloaked != 0))
                return true;
            var title = new StringBuilder(512);
            GetWindowText(hwnd, title, title.Capacity);
            if (!(title.ToString().Contains("BD Explorer") || title.ToString().Contains("MTT File Manager"))) return true;
            result = hwnd;
            return false;
        }, IntPtr.Zero);
        return result;
    }

    public static IntPtr GetIcon(IntPtr hwnd, int kind, uint dpi) {
        IntPtr icon;
        return SendMessageTimeout(hwnd, 0x7f, new IntPtr(kind), new IntPtr(dpi),
            0x0002, 1000, out icon) != IntPtr.Zero ? icon : IntPtr.Zero;
    }
    [DllImport("shell32.dll", EntryPoint="SHDefExtractIconW", CharSet=CharSet.Unicode)]
    public static extern int Extract(string path, int index, uint flags, out IntPtr big, out IntPtr small, uint sizes);
}
'@

    function Assert-ExplorerWindowIcons([IntPtr]$window) {
        $dpi = [uint32][Math]::Max(96, [int][MttWindowIcons]::GetDpiForWindow($window))
        $sizes = [uint32]([MttWindowIcons]::GetSystemMetricsForDpi(11, $dpi) -bor
            ([MttWindowIcons]::GetSystemMetricsForDpi(49, $dpi) -shl 16))
        $localBig = [IntPtr]::Zero
        $localSmall = [IntPtr]::Zero
        try {
            $explorer = Join-Path ([Environment]::GetFolderPath('Windows')) 'explorer.exe'
            $hr = [MttWindowIcons]::Extract($explorer, 0, 0, [ref]$localBig, [ref]$localSmall, $sizes)
            if ($hr -ne 0 -or $localBig -eq [IntPtr]::Zero -or $localSmall -eq [IntPtr]::Zero) {
                throw 'Could not load both local Explorer icon sizes'
            }
            for ($kind = 0; $kind -le 1; $kind++) {
                $native = if ($kind -eq 0) { $localSmall } else { $localBig }
                $live = [MttWindowIcons]::GetIcon($window, $kind, $dpi)
                if ($live -eq [IntPtr]::Zero) { throw "Missing MTT window icon kind $kind" }
                $a = $b = $wrappedA = $wrappedB = $null
                try {
                    $wrappedA = [System.Drawing.Icon]::FromHandle($live)
                    $wrappedB = [System.Drawing.Icon]::FromHandle($native)
                    $a = $wrappedA.ToBitmap()
                    $b = $wrappedB.ToBitmap()
                    if ($a.Size -ne $b.Size) { throw "MTT window icon size differs, kind $kind" }
                    for ($y = 0; $y -lt $a.Height; $y++) {
                        for ($x = 0; $x -lt $a.Width; $x++) {
                            if ($a.GetPixel($x, $y).ToArgb() -ne $b.GetPixel($x, $y).ToArgb()) {
                                throw "MTT native icon differs from local Explorer, kind $kind at $x,$y"
                            }
                        }
                    }
                    Write-Host "MTT live window icon kind $kind, $($a.Width)x$($a.Height): pixel-exact local Explorer match."
                } finally {
                    foreach ($object in @($a, $b, $wrappedA, $wrappedB)) {
                        if ($null -ne $object) { $object.Dispose() }
                    }
                }
            }
        } finally {
            if ($localBig -ne [IntPtr]::Zero) { $null = [MttWindowIcons]::DestroyIcon($localBig) }
            if ($localSmall -ne [IntPtr]::Zero -and $localSmall -ne $localBig) {
                $null = [MttWindowIcons]::DestroyIcon($localSmall)
            }
        }
    }

    $originalIds = @((Get-Process BDExplorer -ErrorAction SilentlyContinue).Id)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $proc = Start-Process -FilePath $linkPath -PassThru
    $app = $null
    $window = [IntPtr]::Zero
    try {
        while ($watch.Elapsed.TotalSeconds -lt 30) {
            if ($proc.HasExited) { throw "Launcher exited prematurely: $($proc.ExitCode)" }
            $app = Get-Process BDExplorer -ErrorAction SilentlyContinue | Where-Object {
                $_.Id -notin $originalIds -and $_.Path -eq (Join-Path $cache 'BDExplorer.exe')
            } | Select-Object -First 1
            if ($app) {
                $window = [MttWindowIcons]::FindVisibleMainWindow([uint32]$app.Id)
                if ($window -ne [IntPtr]::Zero) { break }
            }
            Start-Sleep -Milliseconds 250
        }
        if (-not $app -or $window -eq [IntPtr]::Zero) { throw 'Visible, uncloaked BD Explorer window did not appear in 30s' }
        Write-Host ('MTT actual process/window: {0:N3}s, PID {1}' -f $watch.Elapsed.TotalSeconds,$app.Id)
        # The process exists before its eframe creation callback completes.
        # Wait for both icons on the actual visible main window, not the startup window.
        $iconWatch = [Diagnostics.Stopwatch]::StartNew()
        do {
            $window = [MttWindowIcons]::FindVisibleMainWindow([uint32]$app.Id)
            if ($window -ne [IntPtr]::Zero) {
                $dpi = [uint32][Math]::Max(96, [int][MttWindowIcons]::GetDpiForWindow($window))
                if ([MttWindowIcons]::GetIcon($window, 0, $dpi) -ne [IntPtr]::Zero -and
                    [MttWindowIcons]::GetIcon($window, 1, $dpi) -ne [IntPtr]::Zero) { break }
            }
            Start-Sleep -Milliseconds 250
        } while ($iconWatch.Elapsed.TotalSeconds -lt 10)
        if ($window -eq [IntPtr]::Zero) { throw 'MTT root window disappeared during icon initialization' }
        Write-Host ('MTT actual root HWND {0}, icon initialization polling: {1:N3}s' -f $window,$iconWatch.Elapsed.TotalSeconds)
        Assert-ExplorerWindowIcons $window
        # A benign write-open of a verified notice must fail while the app runs.
        # Never alter the notice if this check fails.
        $writeBlocked = $false
        try {
            $write = [IO.File]::Open($license,[IO.FileMode]::Open,[IO.FileAccess]::Write,[IO.FileShare]::ReadWrite)
            $write.Dispose()
        } catch [IO.IOException] { $writeBlocked = $true }
        if (-not $writeBlocked) { throw 'Runtime cache permit unexpected write access' }
        Write-Host 'Verified payload write access denied while launcher runs.'
        $concurrent = Verify-Only 0
        Write-Host ('Concurrent cached verify: {0:N3}s' -f $concurrent)
    } finally {
        if ($app -and -not $app.HasExited) {
            $null = $app.CloseMainWindow()
            if (-not $app.WaitForExit(10000)) { Stop-Process -Id $app.Id -Force }
        }
        if (-not $proc.WaitForExit(10000)) { Stop-Process -Id $proc.Id -Force }
    }
}

Remove-Item -LiteralPath $linkPath
