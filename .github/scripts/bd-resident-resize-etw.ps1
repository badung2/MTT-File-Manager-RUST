$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP){throw 'Disposable Windows Actions runner only.'}
$out=(New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE 'resident-resize-etw-proof') -Force).FullName
$provider='Microsoft-Windows-DXGI'
$metadata=@()
foreach($name in @($provider,'Microsoft-Windows-User32','Microsoft-Windows-Win32k')){
    try {
        $p=Get-WinEvent -ListProvider $name -ErrorAction Stop
        $events=@(foreach($e in $p.Events){
            [pscustomobject]@{Id=$e.Id;Version=$e.Version;Task=$e.Task.Name;Opcode=$e.Opcode.Name;Description=$e.Description;Template=$e.Template;Keywords=@($e.Keywords|ForEach-Object {$_.Name})}
        })
        $events|ConvertTo-Json -Depth 6|Set-Content -LiteralPath (Join-Path $out "$name-events.json") -Encoding UTF8
        if($name -eq $provider){$metadata=$events}
        else {
            $messageEvents=@($events|Where-Object {($_.Task+' '+$_.Description+' '+$_.Template) -match '(?i)WM_SIZE|WindowMessage|WindowPosChanged|SendMessage|DispatchMessage|WndProc'})
            $messageEvents|ConvertTo-Json -Depth 6|Set-Content -LiteralPath (Join-Path $out "$name-message-events.json") -Encoding UTF8
        }
    } catch { $_|Out-String|Set-Content -LiteralPath (Join-Path $out "$name-metadata-error.txt") }
}
$selected=@($metadata|Where-Object {$_.Task -match '(?i)ResizeBuffers|Present|CreateSwapChain'})
$selected|ConvertTo-Json -Depth 6|Set-Content -LiteralPath (Join-Path $out 'dxgi-selected-metadata.json') -Encoding UTF8
if(-not @($selected|Where-Object {$_.Task -match 'ResizeBuffers'}).Count){throw 'Installed DXGI manifest has no observable ResizeBuffers event; no guessing event IDs.'}
$ids=@($selected|ForEach-Object {$_.Id}|Sort-Object -Unique)
Write-Host ('DXGI exact event IDs: '+($ids -join ','))
# The user-approved artifact cannot be replaced by a rebuilt executable.
$manifest=Get-Content -LiteralPath installer-output/sha256.json -Raw|ConvertFrom-Json
$expectedApp='46CA908F26700BD945E6CACDECEE99D670C2680F0B356C6C792BBC188389DD05'
$expectedService='94672E5F46E7CC679DCCB6FFFAB834D23B010C9966FBAB1F3390ABC15BEF8AE0'
$expectedSetup='D2DF5DCD54BAB8B451BE963EC65D2FD7BCCA406B52D0BFA31E9D2B8B04A1B383'
if($manifest.commit -ne '0920c51d56638769d7ead7d15475bc7f1023377e' -or $manifest.binaries.'mtt-file-manager.exe' -ne $expectedApp -or $manifest.binaries.'mtt-search-service.exe' -ne $expectedService -or $manifest.setup -ne $expectedSetup -or $manifest.argus_binary_sha256 -ne $env:BD_EXPLORER_EMBEDDED_ARGUS_SHA256){throw 'Exact source/setup manifest mismatch.'}
$apps=@(Get-ChildItem -LiteralPath tested-release -Recurse -Filter mtt-file-manager.exe -File)
if($apps.Count -ne 1){throw 'Expected exactly one raw app.'}
$release=$apps[0].Directory.FullName
foreach($name in @('mtt-file-manager.exe','mtt-search-service.exe','pdfium.dll')){
    if((Get-FileHash -LiteralPath (Join-Path $release $name) -Algorithm SHA256).Hash -ne $manifest.binaries.$name){throw "Raw byte mismatch: $name"}
}
if((Get-FileHash -LiteralPath installer-output/BD-Explorer-Setup-x64.exe -Algorithm SHA256).Hash -ne $expectedSetup){throw 'Installer byte mismatch'}
$manifest|ConvertTo-Json -Depth 5|Set-Content -LiteralPath (Join-Path $out 'validated-binaries.json') -Encoding UTF8
# One bounded ETW session, one actual immutable installed app run.
$trace=Join-Path $out 'dxgi.etl'
$session='BDExplorerDxgi_'+$env:GITHUB_RUN_ID
& logman.exe start $session -ets -p $provider 0xFFFFFFFFFFFFFFFF 0x5 -o $trace -f bin -max 128 -bs 64 -nb 16 128
if($LASTEXITCODE){throw "Cannot start exact DXGI ETW provider: $LASTEXITCODE"}
$fixtureExit=-1
try {
    & powershell.exe -NoProfile -Sta -File installer/tests/argus-installed-only.ps1 -Installer installer-output/BD-Explorer-Setup-x64.exe -ReleaseDirectory $release -DisposableCi -ProofScope OpeningAnimation -RapidCadence -RapidCadenceMode both -RapidCadencePointer still
    $fixtureExit=$LASTEXITCODE
} finally {
    & logman.exe query $session -ets | Out-File -LiteralPath (Join-Path $out 'trace-session.txt') -Encoding UTF8
    & logman.exe stop $session -ets
    if($LASTEXITCODE){throw "Cannot stop own ETW session: $LASTEXITCODE"}
}
$proof='opening-animation-proof/rapid-cadence.json'
if(-not (Test-Path -LiteralPath $proof)){throw "No actual cadence measurements (fixture exit $fixtureExit)."}
$fixture=Get-Content -LiteralPath $proof -Raw|ConvertFrom-Json
$rows=@($fixture.RapidCadenceMatrix)
if($fixture.CandidateSHA256 -ne $expectedApp -or $rows.Count -ne 12){throw 'Incomplete/wrong actual fixture; do not infer from another process.'}
$roots=@($rows|ForEach-Object {[int]$_.ExactRootPid}|Sort-Object -Unique)
if($roots.Count -ne 1){throw 'Expected one actual app PID.'}
$complete='opening-animation-proof/opening-animation.json'
$finalProof=Get-Content -LiteralPath $complete -Raw|ConvertFrom-Json
if(-not $finalProof.SettingsRestored){throw 'Disposable UI settings cleanup not verified.'}
$size=(Get-Item -LiteralPath $trace).Length
if($size -ge 128MB){throw 'ETW trace reached size cap; observations incomplete.'}
# Convert filtered event records to exact UTC milliseconds and named payloads.
# The trace stays on the disposable runner; only this fixture's product PID
# is used in the analysis.
$eventNames=@{}
foreach($e in $selected){$eventNames["$($e.Id):$($e.Version)"]=$e}
try {
    $records=Get-WinEvent -FilterHashtable @{Path=$trace;ProviderName=$provider;Id=$ids} -Oldest -ErrorAction Stop
} catch {
    $_|Out-String|Set-Content -LiteralPath (Join-Path $out 'filter-fallback.txt')
    $records=Get-WinEvent -Path $trace -Oldest -ErrorAction Stop|Where-Object {$_.ProviderName -eq $provider -and $ids -contains $_.Id}
}
$events=@(foreach($r in $records){
    if($roots -notcontains [int]$r.ProcessId){continue}
    $d=$eventNames["$($r.Id):$($r.Version)"]
    if(-not $d){continue}
    $xml=[xml]$r.ToXml()
    $payload=[ordered]@{}
    $i=0
    foreach($x in $xml.SelectNodes("//*[local-name()='EventData']/*[local-name()='Data']")){
        $n=$x.GetAttribute('Name')
        if([string]::IsNullOrWhiteSpace($n)){$n="Data$i"}
        $payload[$n]=$x.InnerText
        $i++
    }
    [pscustomobject]@{AtEpochMs=([DateTimeOffset]$r.TimeCreated).ToUnixTimeMilliseconds();TimestampUtc=$r.TimeCreated.ToUniversalTime().ToString('O');Id=$r.Id;Version=$r.Version;Task=$d.Task;Opcode=$d.Opcode;Pid=$r.ProcessId;Tid=$r.ThreadId;Data=$payload;Xml=$r.ToXml()}
})
if(-not @($events|Where-Object {$_.Task -match 'ResizeBuffers'}).Count){throw 'No actual DXGI ResizeBuffers events for the exact fixture PID.'}
$events|ConvertTo-Json -Depth 8|Set-Content -LiteralPath (Join-Path $out 'exact-root-dxgi-events.json') -Encoding UTF8
# Preserve standard ETW event loss/accounting; tracerpt is a Windows OS tool.
try {
    & tracerpt.exe $trace -summary (Join-Path $out 'trace-summary.txt') -report (Join-Path $out 'trace-report.xml') -o (Join-Path $out 'trace-transient.csv') -of CSV -y | Out-File -LiteralPath (Join-Path $out 'tracerpt-console.txt')
    if(Test-Path (Join-Path $out 'trace-transient.csv')){Remove-Item -LiteralPath (Join-Path $out 'trace-transient.csv') -Force}
} catch { $_|Out-String|Set-Content -LiteralPath (Join-Path $out 'tracerpt-error.txt') }
# Correlation is deliberately diagnostic, not a product PASS. For each
# accepted exact fixture row, expose every relevant event from actual hide
# through the first new release. Do not conflate another surface with root.
$opening=Get-Content -LiteralPath opening-animation-proof/diagnostic.log
$hides=@(foreach($line in $opening){if($line -match 'resident native hide held=true' -and $line -match 'captured_at_epoch_ms=(\d+)'){[long]$Matches[1]}})
$correlated=@(foreach($row in $rows){
    $hide=@($hides|Where-Object {$_ -le $row.MarkEpochMs}|Select-Object -Last 1)
    if($hide.Count -ne 1){throw "Missing exact native hide for $($row.Stage)"}
    $fallback=@($row.RetainedFallback|Where-Object {$_.Line -match 'reason=pixels_changed'}|Select-Object -First 1)
    $release=$row.MarkEpochMs+$row.NativeEffect.ReleaseMs
    $start=$hide[0]-5
    $cut=if($fallback.Count -eq 1){$row.MarkEpochMs+$fallback[0].RelativeMs}else{$release}
    $during=@($events|Where-Object {$_.AtEpochMs -ge $start -and $_.AtEpochMs -le $release+5})
    $resizeBefore=@($during|Where-Object {$_.Task -match 'ResizeBuffers' -and $_.AtEpochMs -le $cut+1})
    $fixtureBounds=($fixture.CadenceFixtures|Where-Object {$_.Mode -eq $row.Mode}|Select-Object -First 1).Bounds
    $evidence=[pscustomobject]@{Stage=$row.Stage;Pid=$row.ExactRootPid;Hwnd=$row.ExactRootHwnd;NativeHideAt=$hide[0];LaunchAt=$row.MarkEpochMs;GateAt=$row.MarkEpochMs+$row.GateEnterMs;PixelGuardAt=if($fallback.Count){$cut}else{$null};ReleaseAt=$release;ClientSize=@(($fixtureBounds[6]-$fixtureBounds[4]),($fixtureBounds[7]-$fixtureBounds[5]));ExactGeometry=$row.ExactGeometry;ActualCopy=$row.CopyVerified;Black=$row.BlackFrames;GuardReasons=@($row.RetainedFallback|ForEach-Object {$_.Line});ResizeBeforeGuard=@($resizeBefore|Select-Object AtEpochMs,Id,Version,Task,Opcode,Pid,Tid,Data);EventsThroughRelease=@($during|Select-Object AtEpochMs,Id,Version,Task,Opcode,Pid,Tid,Data)}
    Write-Host ($evidence|Select-Object Stage,ClientSize,ExactGeometry,ActualCopy,Black,ResizeBeforeGuard|ConvertTo-Json -Compress -Depth 7)
    $evidence
})
$correlated|ConvertTo-Json -Depth 9|Set-Content -LiteralPath (Join-Path $out 'cadence-dxgi-correlation.json') -Encoding UTF8
[pscustomobject]@{DiagnosticOnly=$true;FixtureExit=$fixtureExit;ExactRows=$rows.Count;RootPid=$roots[0];TraceBytes=$size;FilteredEvents=$events.Count;ResizeEvents=@($events|Where-Object {$_.Task -match 'ResizeBuffers'}).Count;SettingsRestored=$finalProof.SettingsRestored}|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $out 'diagnostic-summary.json') -Encoding UTF8
Get-Content -LiteralPath (Join-Path $out 'diagnostic-summary.json')
