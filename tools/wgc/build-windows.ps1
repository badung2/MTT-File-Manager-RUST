param(
    [Parameter(Mandatory=$true)][string]$OutputDirectory
)
$ErrorActionPreference = 'Stop'
$out = [IO.Path]::GetFullPath($OutputDirectory)
$null = New-Item -ItemType Directory -Force -Path $out
$source = Join-Path $PSScriptRoot 'capture-window.cpp'
$exe = Join-Path $out 'mtt-window-capture.exe'
# Use the existing VS developer environment if available; otherwise load
# the installed Windows runner toolchain explicitly. No new downloads.
if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (-not $vs) {
        $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.ARM64 -property installationPath
    }
    if (-not $vs) { throw 'Windows runner Visual C++ toolchain unavailable' }
    $devcmd = Join-Path $vs 'Common7\Tools\VsDevCmd.bat'
    $arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }
    function Import-VsEnv([string]$target,[string]$hostArch) {
        $command = '"' + $devcmd + '" -no_logo -arch=' + $target + ' -host_arch=' + $hostArch + ' && set'
        $lines = cmd.exe /s /c ('"' + $command + '"')
        if ($LASTEXITCODE -ne 0) { return $false }
        foreach ($line in $lines) {
            if ($line -match '^([^=]+)=(.*)$') {
                [Environment]::SetEnvironmentVariable($matches[1],$matches[2],'Process')
            }
        }
        return [bool](Get-Command cl.exe -ErrorAction SilentlyContinue)
    }
    if (-not (Import-VsEnv $arch $arch)) {
        if (-not (Import-VsEnv 'x64' 'x64')) { throw 'Could not initialize existing MSVC environment' }
    }
}
$sdk = $null
if ($env:WindowsSdkDir -and $env:WindowsSDKVersion) {
    $sdk = Join-Path $env:WindowsSdkDir ('Include\'+$env:WindowsSDKVersion.TrimEnd([char]92)+'\cppwinrt')
}
$opts = @('/nologo','/std:c++17','/EHsc','/O2','/W4','/DUNICODE','/D_UNICODE',
    ('/Fo'+(Join-Path $out 'capture-window.obj')),('/Fe'+$exe))
if ($sdk -and (Test-Path -LiteralPath $sdk)) { $opts += '/I' + $sdk }
$opts += @($source,'/link','windowsapp.lib','d3d11.lib','dxgi.lib','dwmapi.lib','user32.lib')
& cl.exe @opts
if ($LASTEXITCODE -ne 0) { throw "Windows Graphics Capture helper build failed ($LASTEXITCODE)" }
Get-Item -LiteralPath $exe
