# The public fork preserves user settings and index-cache data on uninstall.
# The privileged install/upgrade/uninstall tests live in smoke-installed.ps1,
# which runs only on a clean disposable CI VM.
$ErrorActionPreference = 'Stop'
$installerRoot = Split-Path -Parent $PSScriptRoot
$source = Get-Content -LiteralPath (Join-Path $installerRoot 'setup.iss') -Raw
$guard = Get-Content -LiteralPath (Join-Path $installerRoot 'search_service_guard.ps1') -Raw
if ($source -match '(?i)DeleteProgramDataCache|DelTree\(') { throw 'Installer may recursively erase existing cache data.' }
if ($source -notmatch "RunSearchServiceGuard\('Prepare', False\)" -or
    $source -notmatch "RunSearchServiceGuard\('Start', False\)" -or
    $source -notmatch "RunSearchServiceGuard\('Uninstall', True\)") { throw 'Guarded service lifecycle is missing.' }
if ($guard -notmatch 'Assert-FreshCacheFiles' -or $guard -notmatch 'Unexpected existing search cache item') {
    throw 'Unknown existing cache files must not be handed to a fresh service registration.'
}
if ($source -match '(?im)^\s*Source:.*libmpv-2\.dll') { throw 'Public fork must not package libmpv.' }
Write-Output 'Cache preservation, guarded service lifecycle and libmpv exclusion source checks passed.'
