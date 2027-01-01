# Real Task Scheduler installation/disable/re-enable/uninstall proof. VM only.
param(
    [Parameter(Mandatory=$true)][string]$Installer,
    [Parameter(Mandatory=$true)][string]$ReleaseDirectory,
    [Parameter(Mandatory=$true)][switch]$DisposableCi,
    [switch]$CorrectedHelperDiagnostic
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if (-not $DisposableCi -or $env:GITHUB_ACTIONS -ne 'true') {
    throw 'Run only in a clean disposable GitHub Actions Windows VM.'
}
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Resident registration proof requires the actual elevated installer token.'
}
$sid=$identity.User.Value
$prefix='BDExplorer-Resident-'
$name=$prefix+$sid
$marker='BD Explorer resident login (E3A9F1B2-7C4D-4E5F-8A1B-2C3D4E5F6A7B)'
$foreignMarker='Disposable foreign task (resident proof only)'
$foreignName=$prefix+'ForeignProof-'+[guid]::NewGuid().ToString('N')
$install=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'BD Explorer'
$exe=Join-Path $install 'BDExplorer.exe'
$installer=(Resolve-Path -LiteralPath $Installer).Path
$releaseExe=Join-Path (Resolve-Path -LiteralPath $ReleaseDirectory).Path 'mtt-file-manager.exe'
$state=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager\state\app_state.db'
$env:BD_RESIDENT_TEST_DB=$state
$out=New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE 'resident-startup-proof') -Force
$service=New-Object -ComObject 'Schedule.Service'
$service.Connect()
$folder=$service.GetFolder('\')
if ((Test-Path -LiteralPath $install) -or (Test-Path -LiteralPath $state) -or
    @(Get-CimInstance Win32_Service -Filter "Name='MTTFileManagerSearch'").Count -or
    @($folder.GetTasks(1) | Where-Object {$_.Name.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)}).Count) {
    throw 'Expected a disposable, clean runner without BD Explorer, its profile or resident tasks.'
}
function Resolve-Sid([string]$user) {
    if ($user -match '^S-1-[0-9-]+$') { return $user }
    return ([Security.Principal.NTAccount]::new($user).Translate([Security.Principal.SecurityIdentifier])).Value
}
function Find-Task([string]$TaskName) {
    foreach ($task in $folder.GetTasks(1)) {
        if ($task.Name -ieq $TaskName) { return $task }
    }
    return $null
}
function Assert-Task([bool]$Enabled,[string]$Phase) {
    $task=Find-Task $name
    if ($null -eq $task -or $task.Enabled -ne $Enabled) { throw "$Phase expected actual resident task Enabled=$Enabled." }
    $def=$task.Definition
    if ($def.RegistrationInfo.Description -cne $marker -or $def.Actions.Count -ne 1 -or $def.Triggers.Count -ne 1) {
        throw "$Phase task ownership or definition shape mismatch."
    }
    $action=$def.Actions.Item(1); $trigger=$def.Triggers.Item(1)
    $config=[ordered]@{
        task_name=$name; enabled=$task.Enabled; owner_sid=$sid; principal=(Resolve-Sid $def.Principal.UserId)
        logon_type=$def.Principal.LogonType; run_level=$def.Principal.RunLevel
        trigger_type=$trigger.Type; trigger_sid=(Resolve-Sid $trigger.UserId); trigger_enabled=$trigger.Enabled
        action_type=$action.Type; executable=$action.Path; arguments=$action.Arguments; working_directory=$action.WorkingDirectory
        execution_time_limit=$def.Settings.ExecutionTimeLimit; multiple_instances=$def.Settings.MultipleInstances
        demand_start=$def.Settings.AllowDemandStart; dacl=$task.GetSecurityDescriptor(5)
    }
    $config | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $out.FullName "$Phase.json") -Encoding UTF8
    if ($config.principal -cne $sid -or $config.trigger_sid -cne $sid -or
        $config.logon_type -ne 3 -or $config.run_level -ne 1 -or $config.trigger_type -ne 9 -or -not $config.trigger_enabled -or
        $config.action_type -ne 0 -or $config.executable -ine $exe -or $config.arguments -cne '--resident-startup' -or
        $config.working_directory -ine $install -or $config.execution_time_limit -cne 'PT0S' -or
        $config.multiple_instances -ne 2 -or $config.demand_start) {
        throw "$Phase unsafe or different logon task definition."
    }
    $acl=[Security.AccessControl.RawSecurityDescriptor]::new($config.dacl)
    $trusted=@('S-1-5-32-544','S-1-5-18')
    if ($null -eq $acl.DiscretionaryAcl -or $acl.Owner.Value -notin $trusted -or
        -not ($acl.ControlFlags -band [Security.AccessControl.ControlFlags]::DiscretionaryAclProtected)) {
        throw "$Phase task owner/DACL is unsafe."
    }
    foreach ($ace in $acl.DiscretionaryAcl) {
        if ($ace -isnot [Security.AccessControl.QualifiedAce] -or
            ($ace.AceQualifier -eq [Security.AccessControl.AceQualifier]::AccessAllowed -and
             $ace.SecurityIdentifier.Value -notin $trusted)) { throw "$Phase privileged task has untrusted ACE." }
    }
    Write-Host "$($Phase): actual SID=$sid Logon=InteractiveToken Highest logon trigger same SID, enabled=$Enabled, exact protected action, trusted task DACL."
    return $task
}
function Run-Process([string]$Path,[string[]]$Arguments,[int]$Seconds,[bool]$ExpectSuccess) {
    $p=Start-Process -FilePath $Path -ArgumentList $Arguments -WorkingDirectory (Split-Path $Path) -PassThru
    if (-not $p.WaitForExit($Seconds*1000)) { $p.Kill(); $p.WaitForExit(); throw "Timed out: $Path" }
    if (($p.ExitCode -eq 0) -ne $ExpectSuccess) { throw "$Path unexpected exit=$($p.ExitCode)." }
    Write-Host "$(Split-Path -Leaf $Path) exit=$($p.ExitCode)"
}
function Run-Setup([string]$Path,[string]$Phase,[bool]$ExpectSuccess=$true) {
    $log=Join-Path $out.FullName "$Phase.log"
    $args=@('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-',('/LOG="{0}"' -f $log))
    if ($Path -ieq $installer) { $args += '/LANG=korean' }
    try { Run-Process $Path $args 240 $ExpectSuccess }
    catch {
        if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Tail 80 | Write-Host }
        throw
    }
}
# Keep the original candidate assertion fail-closed. A diagnostic retry cannot
# promote a failed installer registration to PASS, even if this retry succeeds.
function Invoke-ExactHelper([ValidateSet('Enable','Disable','Uninstall')][string]$Mode,[string]$Phase,[bool]$ExpectSuccess) {
    $scriptPath=Join-Path (Split-Path -Parent $PSScriptRoot) 'resident_startup.ps1'
    $script=[IO.File]::ReadAllText($scriptPath).Replace("`r`n","`n")
    # Mirror the production compressed, static embedded helper. No executable
    # or script path is substituted into the fixed decoder bootstrap.
    $memory=[IO.MemoryStream]::new()
    $gzip=[IO.Compression.GZipStream]::new($memory,[IO.Compression.CompressionLevel]::Optimal,$true)
    try { $bytes=[Text.Encoding]::UTF8.GetBytes($script);$gzip.Write($bytes,0,$bytes.Length) } finally { $gzip.Dispose() }
    $payload=[Convert]::ToBase64String($memory.ToArray());$memory.Dispose()
    $bootstrap='$m=[IO.MemoryStream]::new([Convert]::FromBase64String('''+$payload+'''));$g=[IO.Compression.GZipStream]::new($m,[IO.Compression.CompressionMode]::Decompress);$r=[IO.StreamReader]::new($g,[Text.Encoding]::UTF8);try { & ([ScriptBlock]::Create($r.ReadToEnd())) } finally { $r.Dispose() }'
    $encoded=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($bootstrap))
    if ($encoded.Length -gt 30000) { throw 'Exact helper exceeds the production argv bound.' }
    $system=[Environment]::SystemDirectory
    $psDir=Join-Path $system 'WindowsPowerShell\v1.0'
    $psi=[Diagnostics.ProcessStartInfo]::new()
    $psi.FileName=Join-Path $psDir 'powershell.exe'
    $psi.Arguments='-NoLogo -NoProfile -NonInteractive -EncodedCommand '+$encoded
    $psi.WorkingDirectory=$system
    $psi.UseShellExecute=$false
    $psi.CreateNoWindow=$true
    $psi.RedirectStandardOutput=$true
    $psi.RedirectStandardError=$true
    $psi.EnvironmentVariables['BD_EXPLORER_RESIDENT_MODE']=$Mode
    $psi.EnvironmentVariables['BD_EXPLORER_RESIDENT_EXE']=$exe
    $psi.EnvironmentVariables['PSModulePath']=Join-Path $psDir 'Modules'
    $psi.EnvironmentVariables['PATH']=$system
    $child=[Diagnostics.Process]::Start($psi)
    $childOut=$child.StandardOutput.ReadToEndAsync()
    $childErr=$child.StandardError.ReadToEndAsync()
    if (-not $child.WaitForExit(18000)) { $child.Kill(); $child.WaitForExit(); throw 'Exact embedded helper timed out at 18 seconds.' }
    $childOut.GetAwaiter().GetResult() | Set-Content -LiteralPath (Join-Path $out.FullName "$Phase-stdout.txt") -Encoding UTF8
    $childErr.GetAwaiter().GetResult() | Set-Content -LiteralPath (Join-Path $out.FullName "$Phase-stderr.txt") -Encoding UTF8
    Write-Host "Exact source helper $Mode diagnostic exit=$($child.ExitCode), encoded_chars=$($encoded.Length)"
    Get-Content -LiteralPath (Join-Path $out.FullName "$Phase-stdout.txt") | Write-Host
    Get-Content -LiteralPath (Join-Path $out.FullName "$Phase-stderr.txt") | Write-Host
    if (($child.ExitCode -eq 0) -ne $ExpectSuccess) { throw "Source helper $Mode unexpected exit=$($child.ExitCode)" }
}
function Invoke-ResidentDiagnosis {
    Write-Host 'Collecting exact candidate maintenance error and disposable runner identity.'
    $diag=[ordered]@{ identity_sid=$sid; session=(Get-Process -Id $PID).SessionId;
        installer_generation=(Get-ItemPropertyValue -LiteralPath 'HKLM:\SOFTWARE\MTT-File-Manager' -Name InstallGeneration -ErrorAction SilentlyContinue);
        profile_present=(Test-Path -LiteralPath $state); executable=$exe; shell_owners=@(); tasks=@() }
    foreach ($shell in Get-CimInstance Win32_Process -Filter "Name='explorer.exe'") {
        $owner=Invoke-CimMethod -InputObject $shell -MethodName GetOwnerSid
        $diag.shell_owners+=@([ordered]@{session=$shell.SessionId; sid=$owner.Sid; owner_result=$owner.ReturnValue})
    }
    foreach ($task in $folder.GetTasks(1)) {
        if ($task.Name.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) {
            $diag.tasks+=@([ordered]@{ name=$task.Name; enabled=$task.Enabled; xml=$task.Xml; dacl=$task.GetSecurityDescriptor(5) })
        }
    }
    $diag | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $out.FullName '01-registration-state.json') -Encoding UTF8
    $diag | ConvertTo-Json -Depth 6 | Write-Host
    $stdout=Join-Path $out.FullName '01-app-sync-stdout.txt'
    $stderr=Join-Path $out.FullName '01-app-sync-stderr.txt'
    $p=Start-Process -FilePath $exe -ArgumentList @('--sync-resident-startup') -WorkingDirectory $install `
        -RedirectStandardOutput $stdout -RedirectStandardError $stderr -PassThru
    if (-not $p.WaitForExit(45000)) { $p.Kill(); $p.WaitForExit(); throw 'Candidate diagnostic timed out.' }
    Write-Host "Exact installed candidate sync diagnostic exit=$($p.ExitCode)"
    foreach ($stream in @($stdout,$stderr)) { if (Test-Path -LiteralPath $stream) { Get-Content -LiteralPath $stream | Write-Host } }
    if ($p.ExitCode -ne 0 -and $null -eq (Find-Task $name)) {
        # Same release-embedded script, same exact fixed path, same account and
        # module path. Run only on this disposable VM to obtain a specific error
        # when the original GUI-subsystem EXE cannot expose its stderr.
        Invoke-ExactHelper 'Enable' '01-embedded-helper' $false
    }
}
function Set-FixturePreference([ValidateSet('true','false')][string]$Value) {
    $env:BD_RESIDENT_TEST_VALUE=$Value
    @'
import os, sqlite3
from pathlib import Path
p=Path(os.environ['BD_RESIDENT_TEST_DB'])
p.parent.mkdir(parents=True,exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute('CREATE TABLE IF NOT EXISTS user_preferences (key TEXT PRIMARY KEY,value TEXT)')
    db.execute('INSERT OR REPLACE INTO user_preferences VALUES (?,?)',('minimize_to_tray',os.environ['BD_RESIDENT_TEST_VALUE']))
'@ | python -
    if ($LASTEXITCODE) { throw 'Could not seed disposable explicit resident preference.' }
}
function New-ForeignFixture([string]$TaskName) {
    # This inert, disabled, same-prefix task is intentionally NOT owned by the app.
    $d=$service.NewTask(0)
    $d.RegistrationInfo.Description=$foreignMarker
    $d.Principal.UserId=$sid
    $d.Principal.LogonType=3
    $d.Principal.RunLevel=0
    $d.Settings.Enabled=$false
    $a=$d.Actions.Create(0)
    $a.Path=Join-Path $env:SystemRoot 'System32\cmd.exe'
    $a.Arguments='/d /c exit /b 0'
    return $folder.RegisterTaskDefinition($TaskName,$d,2,$sid,$null,3,$null)
}
function Remove-ForeignFixture([string]$TaskName) {
    $fixture=Find-Task $TaskName
    if ($null -ne $fixture -and $fixture.Definition.RegistrationInfo.Description -ceq $foreignMarker) {
        $folder.DeleteTask($TaskName,0)
    }
}
function Reject-UnsafeTask([string]$Phase) {
    $bad=Find-Task $name
    if ($null -eq $bad -or $bad.Enabled) { throw 'Expected disabled unsafe synthetic task.' }
    $xml=$bad.Xml
    $sddl=$bad.GetSecurityDescriptor(5)
    Set-FixturePreference 'false'
    Run-Process $exe @('--sync-resident-startup') 25 $false
    $after=Find-Task $name
    if ($null -eq $after -or $after.Xml -cne $xml -or $after.GetSecurityDescriptor(5) -cne $sddl) {
        throw 'Disable mutated the suspicious registration.'
    }
    $serviceBefore=Get-CimInstance Win32_Service -Filter "Name='MTTFileManagerSearch'"
    if ($serviceBefore.State -ne 'Running') { throw 'Expected the installed search service running.' }
    $uninstaller=@(Get-ChildItem -LiteralPath $install -Filter 'unins*.exe' -File)
    if ($uninstaller.Count -ne 1) { throw 'Missing uninstaller for refusal proof.' }
    Run-Setup $uninstaller[0].FullName "$Phase-uninstall-rejected" $false
    $serviceAfter=Get-CimInstance Win32_Service -Filter "Name='MTTFileManagerSearch'"
    $after=Find-Task $name
    if ($null -eq $serviceAfter -or $serviceAfter.State -ne 'Running' -or
        $serviceBefore.ProcessId -ne $serviceAfter.ProcessId -or -not (Test-Path -LiteralPath $exe)) {
        throw 'Resident refusal partially stopped/uninstalled the application or service.'
    }
    if ($null -eq $after -or $after.Xml -cne $xml -or $after.GetSecurityDescriptor(5) -cne $sddl) {
        throw 'Uninstall mutated the suspicious registration.'
    }
    Write-Host "$Phase rejected both disable and uninstall without touching the task or stopping the existing service."
    [ordered]@{phase=$Phase; task_xml_preserved=$true; dacl_preserved=$true; service_pid=$serviceAfter.ProcessId; exe_preserved=$true} |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $out.FullName "$Phase.json") -Encoding UTF8
    # Only this exact task in the verified disposable fixture was altered.
    $folder.DeleteTask($name,0)
    Set-FixturePreference 'true'
    Run-Process $exe @('--sync-resident-startup') 25 $true
    $null=Assert-Task $true "$Phase-restored"
}
$installed=$false
try {
    # A built executable outside Program Files must never create a login task.
    Run-Process $releaseExe @('--sync-resident-startup') 25 $false
    if ($null -ne (Find-Task $name)) { throw 'Raw portable/release executable registered a privileged task.' }
    Run-Setup $installer '01-install-default-on'
    $installed=$true
    if ((Get-FileHash -LiteralPath $exe).Hash -cne (Get-FileHash -LiteralPath $releaseExe).Hash) {
        throw 'Installed task does not point to the verified candidate binary.'
    }
    if ($CorrectedHelperDiagnostic) {
        # Preflight corrected SOURCE on the verified OLD installed binary.
        # Never count this as installer/runtime wiring proof for a new build.
        Write-Host 'DIAGNOSTIC-ONLY: testing exact corrected registrar source, not the old shipped EXE or Setup.'
        Invoke-ExactHelper 'Enable' 'source-01-enable' $true
        $null=Assert-Task $true 'source-01-registered'
        Invoke-ExactHelper 'Disable' 'source-02-disable' $true
        $null=Assert-Task $false 'source-02-disabled'
        Invoke-ExactHelper 'Enable' 'source-03-enable' $true
        $owned=Assert-Task $true 'source-03-reenabled'
        $folder.DeleteTask($owned.Name,0)
        $collision=New-ForeignFixture $name
        $xml=$collision.Xml
        Invoke-ExactHelper 'Enable' 'source-04-collision' $false
        if ((Find-Task $name).Xml -cne $xml) { throw 'Source helper mutated foreign same-name task.' }
        Remove-ForeignFixture $name
        Invoke-ExactHelper 'Enable' 'source-05-recreate' $true
        $null=Assert-Task $true 'source-05-recreated'
        $foreign=New-ForeignFixture $foreignName
        $foreignXml=$foreign.Xml
        Invoke-ExactHelper 'Uninstall' 'source-06-remove' $true
        if ($null -ne (Find-Task $name) -or (Find-Task $foreignName).Xml -cne $foreignXml) { throw 'Source helper ownership cleanup mismatch.' }
        Write-Host 'PASS corrected registrar SOURCE only: actual secure enable, disable, re-enable, same-name foreign rejection, exact owned removal. Rebuild and installer proof still required.'
        return
    }
    try { $null=Assert-Task $true '01-default-on' } catch {
        $original=$_
        try { Invoke-ResidentDiagnosis } catch { Write-Warning "Resident diagnostics failed: $_" }
        throw $original
    }

    Set-FixturePreference 'false'
    $hash=(Get-FileHash -LiteralPath $state).Hash
    Run-Process $exe @('--sync-resident-startup') 25 $true
    $null=Assert-Task $false '02-explicit-off'
    Run-Setup $installer '03-upgrade-explicit-off'
    $null=Assert-Task $false '03-preserved-off-after-upgrade'
    if ((Get-FileHash -LiteralPath $state).Hash -cne $hash) { throw 'Installer changed the explicit OFF preference database.' }

    Set-FixturePreference 'true'
    Run-Process $exe @('--sync-resident-startup') 25 $true
    $null=Assert-Task $true '04-reenabled'

    # Reinstall with the same persisted ON profile, not a fresh no-key profile.
    $onHash=(Get-FileHash -LiteralPath $state).Hash
    Run-Setup $installer '04-upgrade-explicit-on'
    $null=Assert-Task $true '04-preserved-on-after-upgrade'
    if ((Get-FileHash -LiteralPath $state).Hash -cne $onHash) { throw 'Installer changed the explicit ON preference database.' }

    # Explicitly prove that the same task name alone is not ownership.
    $owned=Assert-Task $true '04-owned-before-collision'
    $folder.DeleteTask($owned.Name,0)
    $collision=New-ForeignFixture $name
    $xml=$collision.Xml
    Run-Process $exe @('--sync-resident-startup') 25 $false
    $preserved=Find-Task $name
    if ($null -eq $preserved -or $preserved.Xml -cne $xml) { throw 'Conflicting task was altered.' }
    Write-Host 'Unrelated task with the exact owned name was rejected without any registration mutation.'
    Remove-ForeignFixture $name
    Run-Process $exe @('--sync-resident-startup') 25 $true
    $null=Assert-Task $true '05-recreated-owned'

    # The action, marker, principal and trigger still identify the product,
    # but unsafe scheduler settings must make both disable and uninstall refuse.
    $malformed=Find-Task $name
    $malformed.Enabled=$false
    $badDefinition=$malformed.Definition
    $badDefinition.Settings.Enabled=$false
    $badDefinition.Settings.AllowDemandStart=$true
    $null=$folder.RegisterTaskDefinition($name,$badDefinition,20,$sid,$null,3,
        'O:BAG:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)')
    Reject-UnsafeTask '05b-malformed-settings'

    # A disabled fixture with a nontrusted ACE is outside the protected-task
    # policy even if that ACE grants read only; never enable this fixture.
    $insecure=Find-Task $name
    $insecure.Enabled=$false
    $insecure.SetSecurityDescriptor('O:BAG:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;FR;;;BU)',16)
    Reject-UnsafeTask '05c-insecure-dacl'

    $foreign=New-ForeignFixture $foreignName
    $foreignXml=$foreign.Xml
    $uninstall=@(Get-ChildItem -LiteralPath $install -Filter 'unins*.exe' -File)
    if ($uninstall.Count -ne 1) { throw 'Missing unique uninstaller.' }
    Run-Setup $uninstall[0].FullName '06-uninstall'
    $installed=$false
    if ($null -ne (Find-Task $name)) { throw 'Uninstaller left an owned resident logon task behind.' }
    if (Test-Path -LiteralPath $exe) { throw 'Uninstaller did not remove executable.' }
    $foreignAfter=Find-Task $foreignName
    if ($null -eq $foreignAfter -or $foreignAfter.Xml -cne $foreignXml) { throw 'Uninstall modified an unrelated same-prefix task.' }
    Write-Host 'PASS real protected current-user registration, default ON, stored OFF and ON across same-profile upgrade, re-enable, collision safety, portable exclusion, owned uninstall, unrelated task preserved.'
} finally {
    Remove-ForeignFixture $name
    Remove-ForeignFixture $foreignName
    if ($installed -and (Test-Path -LiteralPath $exe)) {
        # Failure cleanup on this disposable runner, not a user machine.
        try { Run-Process $exe @('--remove-resident-startup') 25 $true } catch { Write-Warning "Owned fixture cleanup: $_" }
    }
}
