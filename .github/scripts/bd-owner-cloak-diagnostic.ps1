# Isolated, opt-in diagnostic; no setup repack, no published candidate executable.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if ($env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP -or -not $env:GITHUB_WORKSPACE) { throw 'Disposable CI only.' }
$out=(New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE 'owner-cloak-proof') -Force).FullName
$expectedApp='1B19DCA26990214D2236B9AFBA43AE8956881A2B589667FA19C7A10E15B74121'
$expectedSetup='CC827D77FB8DE7CD945944772D78F0D66ED5199589FBF216EC8C86B8F9C574F8'
$expectedService='CF6F5D537BE4D9C312EEF2E496FD2C3A0E0A9B81BF06EEEC1CCD1FBC40E6BDC9'
$expectedPdf='1E87882FD4E480FC1CED12D6FB5C1B39F0D920F00A228832422CC8BBC128CB8F'
$manifest=Get-Content -LiteralPath installer-output/sha256.json -Raw|ConvertFrom-Json
if($manifest.commit -ne '58a5108bc36125151014e8b569556f07b0b75206' -or $manifest.binaries.'mtt-file-manager.exe' -ne $expectedApp -or $manifest.binaries.'mtt-search-service.exe' -ne $expectedService -or $manifest.binaries.'pdfium.dll' -ne $expectedPdf -or $manifest.setup -ne $expectedSetup -or $manifest.argus_binary_sha256 -ne $env:BD_EXPLORER_EMBEDDED_ARGUS_SHA256){throw 'Immutable source artifact manifest mismatch.'}
$apps=@(Get-ChildItem -LiteralPath tested-release -Recurse -Filter mtt-file-manager.exe -File)
if($apps.Count -ne 1){throw 'Expected exactly one immutable raw app.'}
$release=$apps[0].Directory.FullName
foreach($name in @('mtt-file-manager.exe','mtt-search-service.exe','pdfium.dll')){
    if((Get-FileHash -LiteralPath (Join-Path $release $name)).Hash -ne $manifest.binaries.$name){throw "Immutable raw digest mismatch: $name"}
}
$setup=(Resolve-Path -LiteralPath installer-output/BD-Explorer-Setup-x64.exe).Path
if((Get-FileHash -LiteralPath $setup).Hash -ne $expectedSetup){throw 'Immutable Setup digest mismatch.'}
$candidate=(Resolve-Path -LiteralPath target/release/mtt-file-manager.exe).Path
$sha=(Get-FileHash -LiteralPath $candidate).Hash
$install=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'MTT File Manager'
$profile=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager'
$cache='C:\ProgramData\MTT-File-Manager'
$exe=Join-Path $install 'mtt-file-manager.exe'
$serviceName='MTTFileManagerSearch'
if(@(Get-CimInstance Win32_Service -Filter "Name='$serviceName'").Count -or (Test-Path -LiteralPath $install) -or (Test-Path -LiteralPath $profile) -or (Test-Path -LiteralPath $cache)){throw 'Expected pristine disposable VM.'}
[ordered]@{OriginalManifest=$manifest;SourceCommit=$env:GITHUB_SHA;CandidateSHA256=$sha;ArtifactRaw=18381679697;ArtifactSetup=18382378158;OriginalRun=53088596544}|ConvertTo-Json -Depth 7|Set-Content -LiteralPath (Join-Path $out 'immutable-inputs.json') -Encoding UTF8
function Run-Setup([string]$path,[string]$label) {
    $log=Join-Path $out ($label+'.log')
    $args=@('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-',('/LOG="{0}"' -f $log))
    if($path -eq $setup){$args+='/LANG=korean'}
    $p=Start-Process -FilePath $path -ArgumentList $args -PassThru
    if(-not $p.WaitForExit(240000)){$p.Kill();throw "$label timeout"}
    if($p.ExitCode -ne 0){throw "$label failed: $($p.ExitCode)"}
}
function Wait-NoOwnedProcesses {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        $live=@(Get-CimInstance Win32_Process|Where-Object {$_.ExecutablePath -in @($exe,(Join-Path $install 'argus\Argus.exe'))})
        if(!$live.Count){return}
        Start-Sleep -Milliseconds 100
    }while($clock.Elapsed.TotalSeconds -lt 8)
    throw 'Disposable app or embedded Argus remained after its fixture ended; refusing to swap/relocate.'
}
function Move-TestProfile([string]$label) {
    Wait-NoOwnedProcesses
    if(Test-Path -LiteralPath $profile){
        if((Get-Item -LiteralPath $profile).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Unexpected profile reparse point.'}
        $dest=Join-Path $env:RUNNER_TEMP ('owner-cloak-profile-'+$env:GITHUB_RUN_ID+'-'+$label)
        if(Test-Path -LiteralPath $dest){throw 'Profile archive path already present.'}
        Move-Item -LiteralPath $profile -Destination $dest
    }
}
function Median($values){$sorted=@($values|Sort-Object);if(!$sorted.Count){return $null};$n=$sorted.Count;if($n%2){return [double]$sorted[[math]::Floor($n/2)]};([double]$sorted[$n/2-1]+[double]$sorted[$n/2])/2}
function P95($values){$sorted=@($values|Sort-Object);if(!$sorted.Count){return $null};[double]$sorted[[math]::Ceiling(.95*$sorted.Count)-1]}
$exitCodes=@{}
$swapped=$false
try{
    Run-Setup $setup 'immutable-clean-install'
    $svc=@(Get-CimInstance Win32_Service -Filter "Name='$serviceName'")
    if($svc.Count -ne 1 -or $svc[0].State -ne 'Running' -or $svc[0].StartMode -ne 'Auto' -or $svc[0].StartName -ne 'LocalSystem' -or $svc[0].PathName -ne ('"'+(Join-Path $install 'mtt-search-service.exe')+'"')){throw 'Original service registration invalid.'}
    foreach($name in @('mtt-file-manager.exe','mtt-search-service.exe','pdfium.dll')){
        if((Get-FileHash -LiteralPath (Join-Path $install $name)).Hash -ne $manifest.binaries.$name){throw "Immutable installed digest mismatch: $name"}
    }
    . ./installer/verify-argus-staging.ps1
    $null=Get-VerifiedArgusBundle (Join-Path $install 'argus') $env:BD_EXPLORER_EMBEDDED_ARGUS_SHA256
    Wait-NoOwnedProcesses
    Copy-Item -LiteralPath $candidate -Destination $exe -Force;$swapped=$true
    if((Get-FileHash -LiteralPath $exe).Hash -ne $sha){throw 'Candidate copy digest mismatch.'}
    $env:MTT_RESIDENT_OWNER_CLOAK_FIXTURE='1'
    foreach($arm in @('A','B')){
        if($arm -eq 'A'){Remove-Item Env:MTT_RESIDENT_OWNER_CLOAK_DIAG -ErrorAction SilentlyContinue}else{$env:MTT_RESIDENT_OWNER_CLOAK_DIAG='1'}
        & powershell.exe -NoProfile -Sta -File tools/windows-ui-check/opening-animation-smoke.ps1 -Candidate $install -DisposableCi -ExpectedSha256 $sha -RapidCadence -RapidCadenceMode both -RapidCadencePointer still
        $exitCodes[$arm]=$LASTEXITCODE
        $path=Join-Path $env:GITHUB_WORKSPACE 'opening-animation-proof'
        if(Test-Path -LiteralPath $path){Move-Item -LiteralPath $path -Destination (Join-Path $out $arm)}
        Move-TestProfile $arm
    }
    & powershell.exe -NoProfile -Sta -File tools/windows-ui-check/argus-tab-smoke.ps1 -Candidate $exe -BaselineCandidate $candidate -Mode installed -ProofScope WorkspaceResetOnly
    $exitCodes['Workspace']=$LASTEXITCODE
    $workspaceShots=Join-Path $env:RUNNER_TEMP 'mtt-argus-actual-shots'
    if(Test-Path -LiteralPath $workspaceShots){Move-Item -LiteralPath $workspaceShots -Destination (Join-Path $out 'workspace-reset')}
    Move-TestProfile 'workspace'
    $a=Get-Content -LiteralPath (Join-Path $out 'A/opening-animation.json') -Raw|ConvertFrom-Json
    $b=Get-Content -LiteralPath (Join-Path $out 'B/opening-animation.json') -Raw|ConvertFrom-Json
    $ar=@($a.RapidCadenceMatrix|Where-Object {$_.RequestedDwellMs -ge 1500 -and -not $_.DirtyWhileHidden})
    $br=@($b.RapidCadenceMatrix|Where-Object {$_.RequestedDwellMs -ge 1500 -and -not $_.DirtyWhileHidden})
    $av=@($ar|ForEach-Object {$_.PostReleaseFirstContentMs})
    $bv=@($br|ForEach-Object {$_.PostReleaseFirstContentMs})
    $medianA=Median $av;$medianB=Median $bv
    $p95A=P95 $av;$p95B=P95 $bv
    $warmImprovement=$medianA-$medianB
    $allBReceipts=$br.Count -eq 5 -and @($br|Where-Object {$_.ExactComposedReceiptCount -eq 1 -and $_.NativeEffect.Retained -and $_.OwnerCloakSamples -gt 0}).Count -eq 5
    $negative=@($b.RapidCadenceMatrix|Where-Object {$_.RequestedDwellMs -lt 550 -or $_.DirtyWhileHidden})
    $noNegativeLeak=$negative.Count -eq 5 -and @($negative|Where-Object {$_.StrictPassed -and $_.OwnerCloakSamples -eq 0 -and -not $_.NativeEffect.Retained}).Count -eq 5
    $ap=$a.OwnerCloakBehind;$bp=$b.OwnerCloakBehind
    $behind=$null -eq $ap.Error -and $null -eq $bp.Error -and -not $ap.OwnerCloakActive -and $bp.OwnerCloakActive -and $bp.OwnerCloakAfterInput -and $ap.ClickReceived -and $bp.ClickReceived -and $ap.TypedText -and $bp.TypedText -and -not $ap.FocusLeak -and -not $bp.FocusLeak -and $bp.UnexpectedActivationLog -eq 0
    $shell=$ap.VisibleTaskbarPositive -and $bp.VisibleTaskbarPositive -and $ap.TaskbarHiddenEntry -eq $bp.TaskbarHiddenEntry -and $ap.VisibleSwitcherPositive -and $bp.VisibleSwitcherPositive -and $ap.HiddenSwitcherUnderlying -and $bp.HiddenSwitcherUnderlying -and -not $ap.HiddenSwitcherEntry -and -not $bp.HiddenSwitcherEntry
    $resource=$ap.GPUCounterAvailable -and $bp.GPUCounterAvailable -and $bp.CpuOneCorePercent -le 15 -and $bp.PrivateDeltaBytes -le 64MB -and @($bp.Metrics|Where-Object {-not $_.OwnerCloak -or -not $_.NativeVisible -or $_.NativeCloak -ne 1 -or $_.Foreground}).Count -eq 0
    $closeA=($a.RapidCadenceMatrix|Measure-Object ActualNativeCloseTransitionFrames -Sum).Sum
    $closeB=($b.RapidCadenceMatrix|Measure-Object ActualNativeCloseTransitionFrames -Sum).Sum
    $exact=$a.CandidateSHA256 -eq $sha -and $b.CandidateSHA256 -eq $sha -and $ar.Count -eq 5 -and $br.Count -eq 5 -and @(Compare-Object $ar.Stage $br.Stage).Count -eq 0
    $safe=$exitCodes.A -eq 0 -and $exitCodes.B -eq 0 -and $exitCodes.Workspace -eq 0 -and $a.SettingsRestored -and $b.SettingsRestored -and $a.CadenceShard.StrictPassed -and $b.CadenceShard.StrictPassed -and $exact -and $allBReceipts -and $noNegativeLeak -and $behind -and $shell -and $resource -and $closeA -gt 0 -and $closeB -gt 0
    $gain=$medianA -gt 0 -and $medianB -le 100 -and $warmImprovement -ge 50 -and $warmImprovement/$medianA -ge .30 -and $p95B -le $p95A
    $report=[ordered]@{DiagnosticOnly=$true;Go=$safe -and $gain;Safe=$safe;Gain=$gain;ExactCandidate=$exact;CandidateSHA256=$sha;ExitCodes=$exitCodes;WarmA=$av;WarmB=$bv;MedianA=$medianA;MedianB=$medianB;P95A=$p95A;P95B=$p95B;WarmImprovementMs=$warmImprovement;ExactReceipts=$allBReceipts;NegativeControls=$noNegativeLeak;UnderlyingActualInput=$behind;ShellActualWitness=$shell;ResourceProof=$resource;ActualCloseFramesA=$closeA;ActualCloseFramesB=$closeB}
    $report|ConvertTo-Json -Depth 8|Set-Content -LiteralPath (Join-Path $out 'comparison.json') -Encoding UTF8
    $report|ConvertTo-Json -Depth 8|Write-Host
    if(-not $report.Go){throw 'Owner-cloak experiment no-go: at least one required actual witness or benefit gate not established.'}
}finally{
    $exitCodes|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $out 'fixture-exit-codes.json') -Encoding UTF8
    Remove-Item Env:MTT_RESIDENT_OWNER_CLOAK_DIAG,Env:MTT_RESIDENT_OWNER_CLOAK_FIXTURE -ErrorAction SilentlyContinue
    Wait-NoOwnedProcesses
    if($swapped){
        Copy-Item -LiteralPath (Join-Path $release 'mtt-file-manager.exe') -Destination $exe -Force
        if((Get-FileHash -LiteralPath $exe).Hash -ne $expectedApp){throw 'Original verified installed application was not restored.'}
    }
    if(Test-Path -LiteralPath $install){
        $uninstall=@(Get-ChildItem -LiteralPath $install -Filter 'unins*.exe' -File)
        if($uninstall.Count -ne 1){throw 'Unexpected immutable installer uninstall registration.'}
        Run-Setup $uninstall[0].FullName 'immutable-cleanup-uninstall'
        if(@(Get-CimInstance Win32_Service -Filter "Name='$serviceName'").Count -or (Test-Path -LiteralPath $exe)){throw 'Disposable original Setup cleanup did not finish.'}
        'Exact original app restored and original Setup uninstalled.'|Set-Content -LiteralPath (Join-Path $out 'cleanup.txt')
    }
}
