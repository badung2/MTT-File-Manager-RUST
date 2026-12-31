# Package an already-built matching release artifact. This script never
# invokes Cargo, downloads runtimes, or installs software.
param(
    [Parameter(Mandatory=$true)][string]$ReleaseDirectory,
    [Parameter(Mandatory=$true)][string]$OutputDirectory,
    [Parameter(Mandatory=$true)][string]$ArgusBundleDirectory
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$release = (Resolve-Path -LiteralPath $ReleaseDirectory).Path
. (Join-Path $PSScriptRoot 'verify-argus-staging.ps1')
$argusBundle = Get-VerifiedArgusBundle $ArgusBundleDirectory
foreach ($name in @('mtt-file-manager.exe','mtt-search-service.exe','pdfium.dll')) {
    if (-not (Test-Path -LiteralPath (Join-Path $release $name) -PathType Leaf)) {
        throw "Verified release input missing: $name"
    }
}
. (Join-Path $PSScriptRoot 'assert-no-upstream-updates.ps1')
Assert-BdNoUpstreamUpdateClient (Join-Path $release 'mtt-file-manager.exe')
$pdfium = Join-Path $release 'pdfium.dll'
if ((Get-FileHash -LiteralPath $pdfium).Hash -ne '1E87882FD4E480FC1CED12D6FB5C1B39F0D920F00A228832422CC8BBC128CB8F') {
    throw 'PDFium DLL SHA-256 mismatch.'
}
$fromPath = Get-Command ISCC.exe -ErrorAction SilentlyContinue
$iscc = @(
    $(if ($fromPath) { $fromPath.Source }),
    (Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Inno Setup 6\ISCC.exe'),
    (Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Inno Setup 6\ISCC.exe')
) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
if (-not $iscc) { throw 'Inno Setup 6.5+ compiler not found.' }
$destination = (New-Item -ItemType Directory -Path $OutputDirectory -Force).FullName
$setup = Join-Path $PSScriptRoot 'setup.iss'
& $iscc "/DBuildOutputDir=$release" "/DArgusBundleDir=$argusBundle" "/O$destination" '/FBD-Explorer-Setup-x64' $setup
if ($LASTEXITCODE) { throw "Installer compiler failed: $LASTEXITCODE" }
$installer = Join-Path $destination 'BD-Explorer-Setup-x64.exe'
if (-not (Test-Path -LiteralPath $installer -PathType Leaf)) { throw 'Expected installer was not created.' }
Get-Item -LiteralPath $installer | Select-Object Name, Length
Get-FileHash -LiteralPath $installer -Algorithm SHA256
