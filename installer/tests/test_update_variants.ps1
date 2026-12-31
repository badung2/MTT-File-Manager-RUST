param(
    [string]$CompilerPath = '',
    [string]$WorkDirectory = (Join-Path $env:LOCALAPPDATA (
        'Temp\opencode\update-variants-' + [guid]::NewGuid().ToString('N')))
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$installerRoot = Split-Path -Parent $PSScriptRoot
$repoRoot = Split-Path -Parent $installerRoot
. (Join-Path $installerRoot 'assert-no-upstream-updates.ps1')
if (-not $CompilerPath) {
    $fromPath = Get-Command 'ISCC.exe' -ErrorAction SilentlyContinue
    $CompilerPath = @(
        $(if ($fromPath) { $fromPath.Source }),
        "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
        "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
        "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
}
if (-not $CompilerPath) { throw 'Inno Setup compiler not found.' }
if (Test-Path -LiteralPath $WorkDirectory) { throw 'WorkDirectory must not already exist.' }
$WorkDirectory = (New-Item -ItemType Directory -Path $WorkDirectory).FullName

function Invoke-CompileCase([string]$Name, [string[]]$Defines, [string]$ExpectedSuffix) {
    # ISCC still removes an existing installer from OutputDir with /O-.
    # Keep both the real script and the filename probe inside the fixture.
    $arguments = @('/O-', "/O$WorkDirectory", "/DBuildOutputDir=$WorkDirectory", "/DArgusBundleDir=$WorkDirectory") + $Defines
    $previousPreference = $ErrorActionPreference
    try {
        # Windows PowerShell wraps expected native stderr as ErrorRecords.
        $ErrorActionPreference = 'Continue'
        $output = & $CompilerPath @arguments (Join-Path $installerRoot 'setup.iss') 2>&1
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousPreference
    }
    if ($exitCode -ne 0) {
        throw "$Name failed: $($output -join [Environment]::NewLine)"
    }

    # Compile the real preprocessor header with an assertion on the asset name.
    # This catches changes that would prevent older installed updaters from
    # finding the standard installer, without producing an installer artifact.
    $source = Get-Content -LiteralPath (Join-Path $installerRoot 'setup.iss') -Raw
    $header = $source.Substring(0, $source.IndexOf('[Setup]'))
    $probe = $header + @"

#if InstallerSuffix != "$ExpectedSuffix"
  #error Unexpected installer filename suffix
#endif
[Setup]
AppName=Fixture
AppVersion={#MyAppVersion}
DefaultDirName={tmp}\Fixture
Uninstallable=no
"@
    $probePath = Join-Path $WorkDirectory 'filename-check.iss'
    Set-Content -LiteralPath $probePath -Value $probe -Encoding UTF8
    $output = & $CompilerPath @arguments '/Q' $probePath 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "$Name filename check failed: $($output -join [Environment]::NewLine)"
    }
    Write-Output "$Name passed."
}

try {
    # Inno Setup validates these file inputs but output/installation is disabled.
    foreach ($name in @('mtt-file-manager.exe', 'mtt-search-service.exe', 'pdfium.dll',
        'Argus.exe', 'Argus-0.10.1-source.zip', 'Argus-bundle.json', 'LICENSE.txt', 'THIRD-PARTY-NOTICES.txt')) {
        Set-Content -LiteralPath (Join-Path $WorkDirectory $name) -Value 'fixture'
    }
    # Packaging an old release must fail even when the fixed endpoint spans reads.
    Assert-BdNoUpstreamUpdateClient (Join-Path $WorkDirectory 'mtt-file-manager.exe')
    $endpointFixture = Join-Path $WorkDirectory 'endpoint-test.exe'
    foreach ($needle in @('https://api.github.com/repos/MTTamurex/MTT-File-Manager-RUST/releases/latest','https://github.com/MTTamurex/MTT-File-Manager-RUST/releases/tag/')) {
        $payload = [IO.File]::Create($endpointFixture)
        try {
            $payload.Position = 1MB - 5
            $bytes = [Text.Encoding]::ASCII.GetBytes($needle)
            $payload.Write($bytes,0,$bytes.Length)
        } finally { $payload.Dispose() }
        $rejected = $false
        try { Assert-BdNoUpstreamUpdateClient $endpointFixture }
        catch {
            if ($_.Exception.Message -notlike 'BD Explorer package contains an upstream update endpoint*') { throw }
            $rejected = $true
        }
        if (-not $rejected) { throw 'Old update-enabled executable was not rejected.' }
    }
    Write-Output 'Exact upstream endpoint guard passed absent and split-read tests.'
    Copy-Item -LiteralPath (Join-Path $installerRoot 'search_service_guard.ps1') -Destination $WorkDirectory
    Invoke-CompileCase 'No-update installer excludes a missing helper' @('/DNoOnlineUpdates=1') '-no-update'
    Invoke-CompileCase 'Standard installer excludes a missing helper and keeps its asset name' @() ''
    $installerSource = Get-Content -LiteralPath (Join-Path $installerRoot 'setup.iss') -Raw
    if ($installerSource -match '(?im)^Source:.*mtt-updater\.exe') {
        throw 'The browser-update installer must not package an update helper.'
    }
    $installDelete = [regex]::Match(
        $installerSource,
        '(?ms)^\[InstallDelete\]\s*\r?\n(?<entries>.*?)(?=^\[|\z)'
    ).Groups['entries'].Value
    if ($installDelete -notmatch '(?im)^Type:\s*files;\s*Name:\s*"\{app\}\\mtt-updater\.exe"\s*$') {
        throw 'Both installer editions must remove the retired updater from the application directory.'
    }

    Push-Location -LiteralPath $repoRoot
    try {
        $json = cargo metadata --format-version 1 --no-deps --locked
        if ($LASTEXITCODE -ne 0) { throw 'cargo metadata failed.' }
        $package = ($json | ConvertFrom-Json).packages | Where-Object name -eq 'mtt-file-manager'
        if ($package.features.default -contains 'online-updates') { throw 'BD Explorer must not enable upstream update checks.' }
        if ($package.features.default -notcontains 'notify-watcher') { throw 'Standard build must preserve filesystem watching.' }
        $helper = $package.targets | Where-Object name -eq 'mtt-updater'
        if ($helper) { throw 'The browser-update build must not define an updater binary.' }
        foreach ($name in @('reqwest', 'semver')) {
            $dependency = $package.dependencies | Where-Object name -eq $name
            if (-not $dependency.optional) { throw "$name must be optional." }
        }
        # The text viewer and preview panel render local Markdown in both editions.
        $markdown = $package.dependencies | Where-Object name -eq 'egui_commonmark'
        if ($markdown.optional -or $markdown.uses_default_features -or
            $markdown.features -contains 'load-images' -or $markdown.features -contains 'fetch') {
            throw 'Both editions must keep Markdown rendering without external image or HTTP loaders.'
        }
        Write-Output 'Cargo feature and BD Explorer update-free configuration passed.'

        foreach ($flags in @(@{Name='Standard';Args=@('--features','argus-experiment')}, @{Name='NoUpdate';Args=@('--no-default-features','--features','notify-watcher,argus-experiment')})) {
            $featureArgs = $flags.Args
            $tree = cargo tree -p mtt-file-manager --depth 1 --prefix none --edges normal --locked @featureArgs
            if ($LASTEXITCODE -ne 0) { throw "$($flags.Name) dependency resolution failed." }
            if ($tree -match '^(reqwest|semver) v') {
                throw "$($flags.Name) build still enables an update-only direct dependency."
            }
            if (-not ($tree -match '^egui_commonmark v')) { throw "$($flags.Name) build must retain Markdown rendering." }
            if (-not ($tree -match '^notify v')) { throw "$($flags.Name) build must retain filesystem watching." }
            Write-Output "$($flags.Name) no-update dependency selection passed."
        }
    } finally {
        Pop-Location
    }
} finally {
    Remove-Item -LiteralPath $WorkDirectory -Recurse -Force
}
