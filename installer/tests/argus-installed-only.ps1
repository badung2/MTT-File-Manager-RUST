# Independent desktop proof. Use the preserved exact Setup and release output
# on a fresh disposable, interactive GitHub Actions runner; never repack here.
param(
    [Parameter(Mandatory=$true)][string]$Installer,
    [Parameter(Mandatory=$true)][string]$ReleaseDirectory,
    [Parameter(Mandatory=$true)][switch]$DisposableCi,
    [switch]$CloseTimingDiagnostic,
    [Alias('RapidCadenceDiagnostic')][switch]$RapidCadence,
    [ValidateSet('both','max','normal')][string]$RapidCadenceMode='both',
    [ValidateSet('both','still','hover')][string]$RapidCadencePointer='both',
    [ValidateSet('Full','CloseAndTabs','ResidentOnly','ResidentStartupOnly','ConflictSetup','WorkspaceResetOnly','OpeningAnimation','BorderOpening')][string]$ProofScope='Full'
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (-not $DisposableCi -or $env:GITHUB_ACTIONS -ne 'true') { throw 'Run only in a disposable GitHub Actions VM.' }
if ($RapidCadence -and $ProofScope -ne 'OpeningAnimation') { throw 'Rapid cadence acceptance requires the opening-animation proof scope.' }
if (-not $RapidCadence -and ($RapidCadenceMode -ne 'both' -or $RapidCadencePointer -ne 'both')) { throw 'Cadence shard selectors require rapid cadence acceptance.' }
$serviceName = 'MTTFileManagerSearch'
function Get-MttServiceRegistration { @(Get-CimInstance Win32_Service -Filter "Name='$serviceName'") }
$install = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'BD Explorer'
$cache = 'C:\ProgramData\MTT-File-Manager'
$installer = (Resolve-Path -LiteralPath $Installer).Path
$release = (Resolve-Path -LiteralPath $ReleaseDirectory).Path
$logs = (New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ('mtt-installer-argus-' + [guid]::NewGuid().ToString('N')))).FullName
if (@(Get-MttServiceRegistration).Count -or (Test-Path -LiteralPath $install) -or (Test-Path -LiteralPath $cache)) {
    throw 'Expected a clean VM without an existing MTT product or search service/cache.'
}
function Run-Setup([string]$Path,[string]$Label) {
    $log = Join-Path $logs ($Label+'.log')
    $arguments = @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-',('/LOG="{0}"' -f $log))
    if ($Path -eq $installer) { $arguments += '/LANG=korean' }
    $p = Start-Process -FilePath $Path -ArgumentList $arguments -PassThru
    if (-not $p.WaitForExit(240000)) { $p.Kill(); throw "$Label timed out." }
    if ($p.ExitCode -ne 0) {
        if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Tail 90 | Write-Host }
        throw "$Label unexpected installer exit: $($p.ExitCode)"
    }
    Write-Host "$Label exit $($p.ExitCode)"
}
try {
    Run-Setup $installer 'argus-clean-install'
    $s = @(Get-MttServiceRegistration)
    if ($s.Count -ne 1 -or $s[0].State -ne 'Running' -or $s[0].StartMode -ne 'Auto' -or
        $s[0].StartName -ne 'LocalSystem' -or $s[0].PathName -ne ('"' + (Join-Path $install 'BDExplorerSearchService.exe') + '"')) {
        throw 'Expected protected LocalSystem automatic search service is not running.'
    }
    foreach ($pair in @(@('BDExplorer.exe','mtt-file-manager.exe'),@('BDExplorerSearchService.exe','mtt-search-service.exe'),@('pdfium.dll','pdfium.dll'))) {
        if ((Get-FileHash -LiteralPath (Join-Path $install $pair[0]) -Algorithm SHA256).Hash -ne
            (Get-FileHash -LiteralPath (Join-Path $release $pair[1]) -Algorithm SHA256).Hash) {
            throw "Installed binary does not match verified build: $($pair[0])"
        }
    }
    if (Test-Path (Join-Path $install 'libmpv-2.dll')) { throw 'Unverified libmpv was bundled.' }
    . (Join-Path $PSScriptRoot '../verify-argus-staging.ps1')
    $null = Get-VerifiedArgusBundle (Join-Path $install 'argus')
    Write-Host 'Installed executable, service, PDFium and pinned offline Argus bundle verified.'
    if ($ProofScope -eq 'OpeningAnimation') {
        $openingProof = Join-Path $PSScriptRoot '../../tools/windows-ui-check/opening-animation-smoke.ps1'
        $sha = (Get-FileHash -LiteralPath (Join-Path $release 'mtt-file-manager.exe') -Algorithm SHA256).Hash
        & $openingProof -Candidate $install -DisposableCi -ExpectedSha256 $sha -RapidCadence:$RapidCadence -RapidCadenceMode $RapidCadenceMode -RapidCadencePointer $RapidCadencePointer
    } elseif ($ProofScope -eq 'BorderOpening') {
        $borderProof = Join-Path $PSScriptRoot '../../tools/windows-ui-check/border-opening-smoke.ps1'
        $sha = (Get-FileHash -LiteralPath (Join-Path $release 'mtt-file-manager.exe') -Algorithm SHA256).Hash
        & $borderProof -Candidate (Join-Path $install 'BDExplorer.exe') -DisposableCi -ExpectedSha256 $sha
    } else {
        $argusProof = Join-Path $PSScriptRoot '../../tools/windows-ui-check/argus-tab-smoke.ps1'
        & $argusProof -Candidate (Join-Path $install 'BDExplorer.exe') -Mode installed -BaselineCandidate (Join-Path $release 'mtt-file-manager.exe') -CloseTimingDiagnostic:$CloseTimingDiagnostic -ProofScope $ProofScope
    }
} catch {
    Write-Warning ("Installed desktop proof failed before cleanup: "+$_.Exception.ToString())
    throw
} finally {
    if (Test-Path -LiteralPath $install) {
        $uninstall = @(Get-ChildItem -LiteralPath $install -Filter 'unins*.exe' -File)
        if ($uninstall.Count -ne 1) { throw 'Expected one uninstaller for the fresh disposable installation.' }
        Run-Setup $uninstall[0].FullName 'argus-cleanup-uninstall'
        if (@(Get-MttServiceRegistration).Count -or (Test-Path -LiteralPath (Join-Path $install 'BDExplorer.exe')) -or
            (Test-Path -LiteralPath (Join-Path $install 'argus/Argus.exe'))) {
            throw 'Disposable installation cleanup left service or installed executable.'
        }
        Write-Host 'Disposable installed Argus proof uninstalled the verified product.'
    }
}
