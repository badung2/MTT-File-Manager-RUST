$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if ($env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP) { throw 'Disposable Windows Actions runner only.' }
$out=(New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE 'resident-presentmon-proof') -Force).FullName
$expectedApp='1B19DCA26990214D2236B9AFBA43AE8956881A2B589667FA19C7A10E15B74121'
$expectedSetup='CC827D77FB8DE7CD945944772D78F0D66ED5199589FBF216EC8C86B8F9C574F8'
$expectedService='CF6F5D537BE4D9C312EEF2E496FD2C3A0E0A9B81BF06EEEC1CCD1FBC40E6BDC9'
$expectedPdf='1E87882FD4E480FC1CED12D6FB5C1B39F0D920F00A228832422CC8BBC128CB8F'
$manifest=Get-Content -LiteralPath installer-output/sha256.json -Raw | ConvertFrom-Json
if ($manifest.commit -ne '58a5108bc36125151014e8b569556f07b0b75206' -or
    $manifest.binaries.'mtt-file-manager.exe' -ne $expectedApp -or $manifest.binaries.'mtt-search-service.exe' -ne $expectedService -or
    $manifest.binaries.'pdfium.dll' -ne $expectedPdf -or $manifest.setup -ne $expectedSetup -or
    $manifest.argus_binary_sha256 -ne $env:BD_EXPLORER_EMBEDDED_ARGUS_SHA256) { throw 'Immutable prior artifact manifest mismatch.' }
$apps=@(Get-ChildItem -LiteralPath tested-release -Recurse -Filter mtt-file-manager.exe -File)
if ($apps.Count -ne 1) { throw 'Expected exactly one raw application.' }
$release=$apps[0].Directory.FullName
foreach ($name in @('mtt-file-manager.exe','mtt-search-service.exe','pdfium.dll')) {
    if ((Get-FileHash -LiteralPath (Join-Path $release $name) -Algorithm SHA256).Hash -ne $manifest.binaries.$name) { throw "Raw artifact mismatch: $name" }
}
$setup=(Resolve-Path -LiteralPath installer-output/BD-Explorer-Setup-x64.exe).Path
if ((Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash -ne $expectedSetup) { throw 'Setup bytes do not match immutable artifact.' }
$manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $out 'validated-binaries.json') -Encoding UTF8

# Exact official standalone ETW console, no installer, no overlay/injection.
# Published release asset SHA: https://github.com/GameTechDev/PresentMon/releases/expanded_assets/v2.3.1
$pmPath=Join-Path $env:RUNNER_TEMP ('PresentMon-2.3.1-x64-'+$env:GITHUB_RUN_ID+'.exe')
$pmHash='364E5D98D4D134BD54DD25C22ED2CA2F4883F8BC3ED6502BEE0C151E3436D30C'
Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/GameTechDev/PresentMon/releases/download/v2.3.1/PresentMon-2.3.1-x64.exe' -OutFile $pmPath
if ((Get-FileHash -LiteralPath $pmPath -Algorithm SHA256).Hash -ne $pmHash) { throw 'Official PresentMon asset digest mismatch.' }
$session='BDExplorerExactPresentMon_'+$env:GITHUB_RUN_ID+'_'+$env:GITHUB_RUN_ATTEMPT
$csv=Join-Path $out 'presentmon-exact-app.csv'
$pm=Start-Process -FilePath $pmPath -ArgumentList @('--process_name','mtt-file-manager.exe','--output_file',('"{0}"' -f $csv),
    '--session_name',$session,'--v1_metrics','--qpc_time','--no_console_stats','--no_track_input','--timed','420','--terminate_after_timed') `
    -RedirectStandardOutput (Join-Path $out 'presentmon.stdout.txt') -RedirectStandardError (Join-Path $out 'presentmon.stderr.txt') -NoNewWindow -PassThru
$fixtureExit=-1;$graceful=$false
try {
    Start-Sleep -Milliseconds 800
    if ($pm.HasExited) { throw 'PresentMon ETW recorder exited before the fixture.' }
    # The exact existing physical X/launch route, same PID/HWND, normal + maximized,
    # short and long dwell, real copy/pixel/geometry guards and synthetic dirty row.
    & powershell.exe -NoProfile -Sta -File installer/tests/argus-installed-only.ps1 -Installer $setup -ReleaseDirectory $release -DisposableCi -ProofScope OpeningAnimation -RapidCadence -RapidCadenceMode both -RapidCadencePointer still
    $fixtureExit=$LASTEXITCODE
} finally {
    # Stop only this uniquely named disposable capture, never a generic session.
    if (-not $pm.HasExited) {
        $stop=Start-Process -FilePath $pmPath -ArgumentList @('--session_name',$session,'--terminate_existing_session') -NoNewWindow -PassThru
        if (-not $stop.WaitForExit(10000)) { $stop.Kill() }
    }
    $graceful=$pm.WaitForExit(12000)
    if (-not $graceful) { $pm.Kill(); $pm.WaitForExit() }
    [pscustomobject]@{FixtureExit=$fixtureExit;RecorderExit=$pm.ExitCode;RecorderGraceful=$graceful;Session=$session;PresentMonSha256=$pmHash;QpcFrequency=[Diagnostics.Stopwatch]::Frequency} |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $out 'capture-metadata.json') -Encoding UTF8
    Remove-Item -LiteralPath $pmPath -Force
}
if (-not $graceful -or -not (Test-Path -LiteralPath $csv)) { throw 'ETW recorder produced no complete CSV; no latency conclusion.' }
$proof='opening-animation-proof/rapid-cadence.json'
if (-not (Test-Path -LiteralPath $proof)) { throw 'No exact real pixel fixture.' }
$fixture=Get-Content -LiteralPath $proof -Raw | ConvertFrom-Json
$rows=@($fixture.RapidCadenceMatrix)
$roots=@($rows | ForEach-Object { "$($_.ExactRootPid):$($_.ExactRootHwnd)" } | Sort-Object -Unique)
if ($fixture.CandidateSHA256 -ne $expectedApp -or $roots.Count -ne 1) { throw 'Wrong artifact or mixed native roots.' }
$rootPid=[int]$rows[0].ExactRootPid
$frames=@(Import-Csv -LiteralPath $csv | Where-Object { [int]$_.ProcessID -eq $rootPid })
if ($frames.Count -eq 0) { throw 'PresentMon returned no events for verified root PID.' }
$required=@('QPCTime','SwapChainAddress','Dropped','msInPresentAPI','msUntilRenderComplete','msUntilDisplayed','msUntilRenderStart','msGPUActive','PresentMode')
foreach ($key in $required) { if ($frames[0].PSObject.Properties.Name -notcontains $key) { throw "PresentMon metric unavailable: $key" } }
function Number($value) {
    [double]$parsed=0
    if ([double]::TryParse([string]$value,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$parsed) -and -not [double]::IsNaN($parsed) -and -not [double]::IsInfinity($parsed)) { return $parsed }
    return $null
}
$freq=[double][Diagnostics.Stopwatch]::Frequency
$correlation=@(foreach ($row in $rows) {
    # Fixture C# and PresentMon use the same machine QueryPerformanceCounter.
    # Gate native logger uses wall-clock milliseconds, so allow ~20ms ambiguity.
    if (-not $row.PSObject.Properties['StrictPassed'] -or -not $row.PSObject.Properties['MarkQpc'] -or [long]$row.MarkQpc -le 0) { continue }
    $mark=[long]$row.MarkQpc
    $gate=[double]$row.GateEnterMs
    $completion=$row.NativeCompletionEvidence
    $effect=$row.NativeEffect
    if (-not $completion -or -not $effect) { continue }
    $workerStart=$gate+$completion.ElapsedMs-$completion.GpuMs-$completion.DwmMs
    $releaseMs=[double]$effect.ReleaseMs
    $last=[double]$row.PostReleaseFinalMs+250
    $first=[double]$row.RawHiddenRelativeMs-30
    $evidence=@(foreach ($frame in $frames) {
        $qpc=Number $frame.QPCTime
        if ($null -eq $qpc -or $qpc -le 0) { continue }
        $time=($qpc-$mark)*1000.0/$freq
        if ($time -lt $first -or $time -gt $last) { continue }
        $api=Number $frame.msInPresentAPI
        $render=Number $frame.msUntilRenderComplete
        $gpuStart=Number $frame.msUntilRenderStart
        $gpuActive=Number $frame.msGPUActive
        $display=Number $frame.msUntilDisplayed
        [pscustomobject]@{PresentStartMs=$time;PresentApiMs=$api;PresentReturnMs=if($null -ne $api){$time+$api}else{$null};
            GpuRenderCompleteAfterPresentMs=$render;GpuRenderCompleteMs=if($null -ne $render -and $render -gt 0){$time+$render}else{$null};
            GpuStartAfterPresentMs=$gpuStart;GpuActiveMs=$gpuActive;DisplayAfterPresentMs=$display;
            DisplayMs=if($null -ne $display -and $display -gt 0){$time+$display}else{$null};
            Dropped=$frame.Dropped;SwapChain=$frame.SwapChainAddress;Mode=$frame.PresentMode;Runtime=$frame.Runtime;Qpc=$qpc}
    }) | Sort-Object PresentStartMs
    $evidence=@($evidence)
    $gateFrames=@($evidence | Where-Object { $_.PresentStartMs -ge ($gate-15) -and $_.PresentStartMs -le ($workerStart+20) -and
        $null -ne $_.PresentReturnMs -and $_.PresentReturnMs -le ($workerStart+20) })
    $windowChains=@($evidence | Where-Object { $_.PresentStartMs -ge ($gate-15) -and $_.PresentStartMs -le ($releaseMs+250) } | ForEach-Object {$_.SwapChain} | Sort-Object -Unique)
    # Refuse to guess a surface or which gated Present occurred if there is
    # more than one viable frame or chain. Output raw candidates either way.
    $candidate=if($windowChains.Count -eq 1 -and $gateFrames.Count -eq 1){$gateFrames[0]}else{$null}
    $item=[pscustomobject]@{Stage=$row.Stage;Mode=$row.Mode;DwellMs=$row.ActualRawHiddenToLaunchMs;Dirty=$row.DirtyWhileHidden;Pid=$row.ExactRootPid;Hwnd=$row.ExactRootHwnd;
        StrictPixelProof=$row.StrictPassed;ActualCopy=$row.CopyVerified;BlackFrames=$row.BlackFrames;Geometry=$row.ExactGeometry;FirstAuthenticPixelsMs=$row.PostReleaseFirstContentMs;
        GateEnterMs=$gate;FenceWaitMs=$completion.GpuMs;DwmFlushMs=$completion.DwmMs;EstimatedFenceWaitStartMs=$workerStart;
        ReadyGateMs=$effect.ReadyMs;ReleaseMs=$releaseMs;EffectMs=$effect.EffectMs;GateCandidates=$gateFrames.Count;WindowSwapChains=$windowChains;
        ExactUniqueCandidate=$candidate;HiddenPresentCount=@($evidence | Where-Object {$_.PresentStartMs -lt 0}).Count;
        PresentEvents=$evidence}
    Write-Host ($item | Select-Object -Property @('Stage','DwellMs','StrictPixelProof','GateEnterMs','FenceWaitMs','DwmFlushMs','EstimatedFenceWaitStartMs','ReleaseMs','FirstAuthenticPixelsMs','GateCandidates','WindowSwapChains','ExactUniqueCandidate') | ConvertTo-Json -Depth 6 -Compress)
    $item
})
$correlation | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $out 'presentmon-pixel-correlation.json') -Encoding UTF8
$finalProof=Get-Content -LiteralPath opening-animation-proof/opening-animation.json -Raw | ConvertFrom-Json
$summary=[pscustomobject]@{DiagnosticOnly=$true;FixtureExit=$fixtureExit;Rows=$rows.Count;Root=$roots[0];RootFrames=$frames.Count;Correlated=$correlation.Count;
    StrictRows=@($correlation | Where-Object {$_.StrictPixelProof}).Count;UniqueGateCandidates=@($correlation | Where-Object {$_.ExactUniqueCandidate}).Count;SettingsRestored=$finalProof.SettingsRestored;
    NativeVersion=(Get-CimInstance Win32_OperatingSystem).Caption;QpcFrequency=$freq;CandidateSHA256=$expectedApp}
$summary | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $out 'diagnostic-summary.json') -Encoding UTF8
$summary | ConvertTo-Json
if (-not $finalProof.SettingsRestored -or $correlation.Count -ne 12) { throw 'Incomplete normal/max short/long fixture, preserve observed diagnostic rows only.' }
