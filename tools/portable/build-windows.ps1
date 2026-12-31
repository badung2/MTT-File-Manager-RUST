param(
    [Parameter(Mandatory=$true)][string]$ReleaseDirectory,
    [Parameter(Mandatory=$true)][string]$OutputDirectory,
    [string]$Icon
)
$ErrorActionPreference = 'Stop'
$source = (Resolve-Path -LiteralPath $ReleaseDirectory).Path
. (Join-Path $PSScriptRoot '..\..\installer\assert-no-upstream-updates.ps1')
Assert-BdNoUpstreamUpdateClient (Join-Path $source 'mtt-file-manager.exe')
$out = [IO.Path]::GetFullPath($OutputDirectory)
$null = New-Item -ItemType Directory -Force -Path $out
$work = Join-Path $out 'build-input'
$null = New-Item -ItemType Directory -Force -Path $work
$elapsed = [Diagnostics.Stopwatch]::StartNew()
python (Join-Path $PSScriptRoot 'prepare_payload.py') $source $work
if ($LASTEXITCODE -ne 0) { throw "XZ payload creation failed ($LASTEXITCODE)" }
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc -PathType Leaf)) { throw '.NET Framework 4.x compiler unavailable' }
$exe = Join-Path $out 'BD-Explorer-Portable-x64.exe'
$options = @('/nologo', '/target:winexe', '/platform:x64', '/optimize+', '/warnaserror+', '/reference:System.Windows.Forms.dll',
    '/reference:System.dll', ('/win32manifest:'+(Join-Path $PSScriptRoot 'launcher.manifest')), ('/out:'+ $exe), ('/resource:'+(Join-Path $work 'payload.tar.xz')+',mtt.payload.tar.xz'),
    ('/resource:'+(Join-Path $work 'payload.manifest')+',mtt.payload.manifest'))
if ($Icon) { $options += '/win32icon:' + (Resolve-Path -LiteralPath $Icon).Path }
$options += Join-Path $PSScriptRoot 'PortableLauncher.cs'
$compiler = [Diagnostics.Stopwatch]::StartNew()
& $csc @options
if ($LASTEXITCODE -ne 0) { throw "Portable launcher compiler failed ($LASTEXITCODE)" }
$compiler.Stop()
$elapsed.Stop()
Write-Host ('Compiler: {0:N3}s; total: {1:N3}s' -f $compiler.Elapsed.TotalSeconds,$elapsed.Elapsed.TotalSeconds)
Get-Item -LiteralPath $exe | Select-Object Name,Length | Format-List
Get-FileHash -LiteralPath $exe -Algorithm SHA256
