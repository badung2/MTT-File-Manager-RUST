# Privileged install/uninstall tests are restricted to a clean disposable CI VM.
param(
    [Parameter(Mandatory=$true)][string]$Installer,
    [Parameter(Mandatory=$true)][string]$ReleaseDirectory,
    [Parameter(Mandatory=$true)][switch]$DisposableCi
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (-not $DisposableCi -or $env:GITHUB_ACTIONS -ne 'true') { throw 'Run only in a disposable GitHub Actions VM.' }
$serviceName = 'MTTFileManagerSearch'
function Get-MttServiceRegistration { @(Get-CimInstance Win32_Service -Filter "Name='$serviceName'") }
$install = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'MTT File Manager'
$cache = 'C:\ProgramData\MTT-File-Manager'
$installer = (Resolve-Path -LiteralPath $Installer).Path
$release = (Resolve-Path -LiteralPath $ReleaseDirectory).Path
$logs = (New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ('mtt-installer-' + [guid]::NewGuid().ToString('N')))).FullName
if (@(Get-MttServiceRegistration).Count -or (Test-Path -LiteralPath $install) -or (Test-Path -LiteralPath $cache)) {
    throw 'Expected a clean VM without an existing MTT product or search service/cache.'
}
function Run-Setup([string]$Path,[string]$Label,[bool]$Success) {
    $log = Join-Path $logs ($Label+'.log')
    $arguments = @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-',('/LOG="{0}"' -f $log))
    if ($Path -eq $installer) { $arguments += '/LANG=korean' }
    $p = Start-Process -FilePath $Path -ArgumentList $arguments -PassThru
    if (-not $p.WaitForExit(240000)) { $p.Kill(); throw "$Label timed out." }
    if (($p.ExitCode -eq 0) -ne $Success) {
        if (Test-Path $log) { Get-Content -LiteralPath $log -Tail 90 | Write-Host }
        throw "$Label unexpected installer exit: $($p.ExitCode)"
    }
    if (-not $Success -and (Test-Path $log)) { Get-Content -LiteralPath $log -Tail 15 | Write-Host }
    Write-Host "$Label exit $($p.ExitCode)"
}
# Synthetic name collision: never touch a service that existed before this test.
$foreignPath = '"' + (Join-Path $env:SystemRoot 'System32\cmd.exe') + '" /d /c exit 0'
$null = New-Service -Name $serviceName -BinaryPathName $foreignPath -StartupType Manual
$fixture = @(Get-MttServiceRegistration)
if ($fixture.Count -ne 1 -or $fixture[0].State -ne 'Stopped') { throw 'Could not create the disposable name-collision fixture.' }
$foreignPath = $fixture[0].PathName
try {
    Run-Setup $installer 'foreign-service-rejected' $false
    $s = @(Get-MttServiceRegistration)
    if ($s.Count -ne 1 -or $s[0].PathName -ne $foreignPath -or $s[0].State -ne 'Stopped' -or
        (Test-Path (Join-Path $install 'mtt-file-manager.exe'))) {
        throw 'Installer altered the foreign registration or installed files despite collision.'
    }
    Write-Host 'Foreign same-name service rejected without mutation.'
} finally {
    $s = @(Get-MttServiceRegistration)
    if ($s.Count -eq 1 -and $s[0].PathName -eq $foreignPath) {
        & sc.exe delete $serviceName
        if ($LASTEXITCODE) { throw 'Fixture cleanup failed.' }
    }
}
for ($i=0; $i -lt 30 -and @(Get-MttServiceRegistration).Count; $i++) { Start-Sleep -Milliseconds 200 }
if (@(Get-MttServiceRegistration).Count) { throw 'Collision fixture still exists.' }

Run-Setup $installer 'clean-install' $true
function Assert-Installed {
    $s = @(Get-MttServiceRegistration)
    if ($s.Count -ne 1 -or $s[0].State -ne 'Running' -or $s[0].StartMode -ne 'Auto' -or
        $s[0].StartName -ne 'LocalSystem' -or $s[0].PathName -ne ('"' + (Join-Path $install 'mtt-search-service.exe') + '"')) {
        throw 'Expected protected LocalSystem automatic search service is not running.'
    }
    foreach ($name in @('mtt-file-manager.exe','mtt-search-service.exe','pdfium.dll')) {
        if ((Get-FileHash (Join-Path $install $name)).Hash -ne (Get-FileHash (Join-Path $release $name)).Hash) {
            throw "Installed binary does not match verified build: $name"
        }
    }
    if (Test-Path (Join-Path $install 'libmpv-2.dll')) { throw 'Unverified libmpv was bundled.' }
    Write-Host "Installed app and service hashes, LocalSystem account, protected image path, automatic start, and running status verified. PID $($s[0].ProcessId)."
}
Assert-Installed
if ((Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\MTT-File-Manager').InstallerLanguage -ne 'ko-KR') {
    throw 'Korean setup language was not persisted.'
}

# Verify the installed application as a new ordinary Windows user. The
# randomly generated password is VM-local and never logged.
$user = 'MTTProbe'+([guid]::NewGuid().ToString('N').Substring(0,8))
$secret = ConvertTo-SecureString ('Aa9!' + [guid]::NewGuid().ToString('N')) -AsPlainText -Force
$account = New-LocalUser -Name $user -Password $secret -AccountNeverExpires
$users = Get-LocalGroup -SID 'S-1-5-32-545'
if (-not (Get-LocalGroupMember -Group $users | Where-Object SID -eq $account.SID)) {
    Add-LocalGroupMember -Group $users -Member $account
}
$administrators = Get-LocalGroup -SID 'S-1-5-32-544'
if (Get-LocalGroupMember -Group $administrators | Where-Object SID -eq $account.SID) {
    throw 'Test account unexpectedly has administrator membership.'
}
$cred = [pscredential]::new("$env:COMPUTERNAME\$user",$secret)
$public = [Environment]::GetFolderPath('CommonDocuments')
$initial = (New-Item -ItemType Directory -Path (Join-Path $public ('MTT-Start-'+[guid]::NewGuid().ToString('N')))).FullName
$testName = 'MTTIndexProbe-'+[guid]::NewGuid().ToString('N').Substring(0,12)
$target = (New-Item -ItemType Directory -Path (Join-Path $public $testName)).FullName
[IO.File]::WriteAllText((Join-Path $target 'indexed-ordinary-user.txt'),'synthetic fixture')
$app = $null
try {
    $appArgs = @{FilePath=(Join-Path $install 'mtt-file-manager.exe'); Credential=$cred; LoadUserProfile=$true;
        ArgumentList=@('--open-folder',('"{0}"' -f $initial)); WorkingDirectory=$install; PassThru=$true}
    $app = Start-Process @appArgs
    Start-Sleep -Seconds 3
    if ($app.HasExited) { throw "Installed ordinary-user app exited: $($app.ExitCode)" }
    $processInfo = Get-CimInstance Win32_Process -Filter "ProcessId=$($app.Id)"
    $owner = Invoke-CimMethod -InputObject $processInfo -MethodName GetOwner
    if ($owner.ReturnValue -ne 0 -or $owner.User -ne $user) { throw 'Installed app owner was not the ordinary test account.' }
    Write-Host 'Actual installed app launched under a new standard user without Administrators membership.'
    # Prove actual navigation using the indexed result, not merely SCM readiness.
    & (Join-Path $PSScriptRoot 'search-installed-ui.ps1') -AppId $app.Id -SearchName $testName -ExpectedFolder $target
    $null = $app.CloseMainWindow()
    if (-not $app.WaitForExit(12000)) { $app.Kill(); $app.WaitForExit() }
    $profile = Get-CimInstance Win32_UserProfile | Where-Object SID -eq $account.SID.Value | Select-Object -First 1
    if (-not $profile) { throw 'Standard-user profile was not loaded.' }
    $userState = Join-Path $profile.LocalPath 'AppData\Local\MTT-File-Manager\state\app_state.db'
    # The app intentionally protects its per-user DB. Hash it as that exact
    # ordinary user rather than reading or changing another user's ACL.
    & icacls.exe $initial /grant ('*'+$account.SID.Value+':(OI)(CI)M') | Out-Null
    if ($LASTEXITCODE) { throw 'Could not permit write-back to synthetic fixture only.' }

    function Get-UserStateHash([bool]$CheckInstallPermissions) {
        $proof = Join-Path $initial ('state-proof-'+[guid]::NewGuid().ToString('N')+'.txt')
        $statePath = $userState.Replace("'","''")
        $proofPath = $proof.Replace("'","''")
        $blockedPath = (Join-Path $install ('unauthorized-fixture-'+[guid]::NewGuid().ToString('N')+'.txt')).Replace("'","''")
        $command = '$ErrorActionPreference = "Stop"; '
        if ($CheckInstallPermissions) {
            $command += 'try { [IO.File]::WriteAllText('+"'"+$blockedPath+"'"+',""); throw "Unexpected standard-user installation-directory write"; } catch [UnauthorizedAccessException] { }; '
        }
        $command += '(Get-FileHash -LiteralPath '+"'"+$statePath+"'"+' -Algorithm SHA256).Hash | Set-Content -LiteralPath '+"'"+$proofPath+"'"+' -Encoding ASCII'
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        $check = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -Credential $cred -LoadUserProfile -ArgumentList @('-NoProfile','-NonInteractive','-EncodedCommand',$encoded) -PassThru
        if (-not $check.WaitForExit(15000)) { $check.Kill(); throw 'Ordinary-user state verifier timed out.' }
        if ($check.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $proof)) {
            throw 'Ordinary-user state or protected installation ACL validation failed.'
        }
        $digest=(Get-Content -LiteralPath $proof -Raw).Trim()
        Remove-Item -LiteralPath $proof -Force
        if ($digest -notmatch '^[A-Fa-f0-9]{64}

    $hmac = Join-Path $cache 'hmac_key.bin'
    $cacheHash = (Get-FileHash -LiteralPath $hmac).Hash
    Run-Setup $installer 'upgrade-existing-owned-service' $true
    Assert-Installed
    if ((Get-FileHash -LiteralPath $hmac).Hash -ne $cacheHash) { throw 'Upgrade replaced the search cache authentication key.' }
    if ((Get-UserStateHash $false) -ne $stateHash) { throw 'Upgrade modified the ordinary-user preferences database.' }
    Write-Host 'Same-version upgrade preserved registered service/cache and ordinary-user state.'

    $uninstall = @(Get-ChildItem -LiteralPath $install -Filter 'unins*.exe' -File)
    if ($uninstall.Count -ne 1) { throw 'Expected one uninstaller.' }
    Run-Setup $uninstall[0].FullName 'uninstall' $true
    if (@(Get-MttServiceRegistration).Count) { throw 'Service remained after uninstall.' }
    if (Test-Path (Join-Path $install 'mtt-file-manager.exe')) { throw 'App binary remained after uninstall.' }
    if ((Get-UserStateHash $false) -ne $stateHash -or
        (Get-FileHash -LiteralPath $hmac).Hash -ne $cacheHash) {
        throw 'Uninstall destroyed user state or search-cache data.'
    }
    Write-Host 'Uninstall removed owned app/service, retained ordinary-user preferences and cache.'
} finally {
    if ($app -and -not $app.HasExited) { $app.Kill(); $app.WaitForExit() }
    # Only delete disposable test fixtures; the VM is discarded after tests.
    Remove-LocalUser -Name $user
    Remove-Item -LiteralPath $initial,$target -Recurse -Force
}
) { throw 'Invalid ordinary-user state digest.' }
        return $digest
    }
    $stateHash = Get-UserStateHash $true
    Write-Host 'Standard user could read its own preferences but could not write protected installation directory.'

    $hmac = Join-Path $cache 'hmac_key.bin'
    $cacheHash = (Get-FileHash -LiteralPath $hmac).Hash
    Run-Setup $installer 'upgrade-existing-owned-service' $true
    Assert-Installed
    if ((Get-FileHash -LiteralPath $hmac).Hash -ne $cacheHash) { throw 'Upgrade replaced the search cache authentication key.' }
    if ((Get-UserStateHash $false) -ne $stateHash) { throw 'Upgrade modified the ordinary-user preferences database.' }
    Write-Host 'Same-version upgrade preserved registered service/cache and ordinary-user state.'

    $uninstall = @(Get-ChildItem -LiteralPath $install -Filter 'unins*.exe' -File)
    if ($uninstall.Count -ne 1) { throw 'Expected one uninstaller.' }
    Run-Setup $uninstall[0].FullName 'uninstall' $true
    if (@(Get-MttServiceRegistration).Count) { throw 'Service remained after uninstall.' }
    if (Test-Path (Join-Path $install 'mtt-file-manager.exe')) { throw 'App binary remained after uninstall.' }
    if ((Get-UserStateHash $false) -ne $stateHash -or
        (Get-FileHash -LiteralPath $hmac).Hash -ne $cacheHash) {
        throw 'Uninstall destroyed user state or search-cache data.'
    }
    Write-Host 'Uninstall removed owned app/service, retained ordinary-user preferences and cache.'
} finally {
    if ($app -and -not $app.HasExited) { $app.Kill(); $app.WaitForExit() }
    # Only delete disposable test fixtures; the VM is discarded after tests.
    Remove-LocalUser -Name $user
    Remove-Item -LiteralPath $initial,$target -Recurse -Force
}
