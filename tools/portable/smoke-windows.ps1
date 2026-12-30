param(
    [Parameter(Mandatory=$true)][string]$Launcher,
    [Parameter(Mandatory=$true)][string]$Manifest,
    [switch]$LaunchApp
)
$ErrorActionPreference = 'Stop'
$launcher = (Resolve-Path -LiteralPath $Launcher).Path
$manifestLines = @(Get-Content -LiteralPath $Manifest)
$archiveHash = $manifestLines[1].Split([char]9)[0]
$cacheRoot = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager-Portable'
$cache = Join-Path $cacheRoot ('app-' + $archiveHash)
if (Test-Path -LiteralPath $cache) { throw 'Smoke test requires untouched payload cache' }

$linkPath = [IO.Path]::ChangeExtension($launcher, '.lnk')
if (Test-Path -LiteralPath $linkPath) { throw 'Smoke test requires no preexisting shortcut' }
$shortcutProcess = Start-Process -FilePath $launcher -ArgumentList '--create-shortcut' -PassThru
if (-not $shortcutProcess.WaitForExit(15000)) {
    Stop-Process -Id $shortcutProcess.Id -Force
    throw 'Portable shortcut creator timed out'
}
if ($shortcutProcess.ExitCode -ne 0) { throw "Portable shortcut creator exit $($shortcutProcess.ExitCode)" }
$shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($linkPath)
$expectedIcon = (Join-Path ([Environment]::GetFolderPath('Windows')) 'explorer.exe') + ',0'
if ($shortcut.TargetPath -ne $launcher -or $shortcut.WorkingDirectory -ne (Split-Path -Parent $launcher) -or
    $shortcut.IconLocation.Replace(', ', ',') -ne $expectedIcon) {
    throw "Incorrect shortcut: $($shortcut.TargetPath) / $($shortcut.IconLocation)"
}
if (Test-Path -LiteralPath $cache) { throw 'Shortcut creation unexpectedly extracted the app' }
Remove-Item -LiteralPath $linkPath
Write-Host 'Opt-in shortcut targets the portable launcher and uses the installed Explorer icon.'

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
    $originalIds = @((Get-Process mtt-file-manager -ErrorAction SilentlyContinue).Id)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $proc = Start-Process -FilePath $launcher -PassThru
    $app = $null
    try {
        while ($watch.Elapsed.TotalSeconds -lt 30) {
            if ($proc.HasExited) { throw "Launcher exited prematurely: $($proc.ExitCode)" }
            $app = Get-Process mtt-file-manager -ErrorAction SilentlyContinue | Where-Object {
                $_.Id -notin $originalIds -and $_.Path -eq (Join-Path $cache 'mtt-file-manager.exe') -and $_.MainWindowHandle -ne 0
            } | Select-Object -First 1
            if ($app) { break }
            Start-Sleep -Milliseconds 250
        }
        if (-not $app) { throw 'MTT main window did not appear in 30s' }
        Write-Host ('MTT actual process/window: {0:N3}s, PID {1}' -f $watch.Elapsed.TotalSeconds,$app.Id)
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
