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
    # Read the synthetic user's private state with that user's authenticated
    # token. No ACL change, owner override, second child process, or privilege bypass.
    Add-Type @'
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Security;
using System.Security.Cryptography;
using System.Security.Principal;
public static class MttOrdinaryStateProbe {
    [DllImport("advapi32.dll", EntryPoint="LogonUserW", CharSet=CharSet.Unicode, SetLastError=true)]
    private static extern bool LogonUser(string user,string domain,IntPtr password,int type,int provider,out IntPtr token);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
    public static string Hash(string user,string domain,SecureString secret,string state,string blockedWrite) {
        IntPtr password=Marshal.SecureStringToGlobalAllocUnicode(secret), token=IntPtr.Zero;
        try {
            if(!LogonUser(user,domain,password,2,0,out token)) throw new Win32Exception(Marshal.GetLastWin32Error());
            using(WindowsImpersonationContext context=WindowsIdentity.Impersonate(token)) {
                if(!String.IsNullOrEmpty(blockedWrite)) {
                    bool refused=false;
                    try { using(var stream=new FileStream(blockedWrite,FileMode.CreateNew,FileAccess.Write,FileShare.None)) {} }
                    catch(UnauthorizedAccessException) { refused=true; }
                    if(!refused) throw new IOException("Unexpected ordinary-user write in protected installation directory.");
                }
                using(var stream=File.OpenRead(state))
                using(var sha=SHA256.Create()) return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-","");
            }
        } finally {
            if(token!=IntPtr.Zero) CloseHandle(token);
            Marshal.ZeroFreeGlobalAllocUnicode(password);
        }
    }
}
'@
    function Get-UserStateHash([bool]$CheckInstallPermissions) {
        $blockedPath = if ($CheckInstallPermissions) {
            Join-Path $install ('unauthorized-fixture-'+[guid]::NewGuid().ToString('N')+'.txt')
        } else { '' }
        $digest = [MttOrdinaryStateProbe]::Hash($user,$env:COMPUTERNAME,$secret,$userState,$blockedPath)
        if ($digest -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Invalid ordinary-user state digest.' }
        return $digest
    }
    $stateHash = $null
    $stateProofError = $null
    try {
        $stateHash = Get-UserStateHash $true
        Write-Host 'Standard user could read its own preferences but could not write protected installation directory.'
    } catch {
        $stateProofError = $_.Exception.Message
        Write-Warning "Ordinary-user state integrity probe failed: $stateProofError"
    }

    # Same path/account is not sufficient: deliberately grant only this
    # disposable test user SERVICE_CHANGE_CONFIG, prove setup refuses without
    # stopping the trusted service, then restore its original DACL.
    $beforeWeak = @(Get-MttServiceRegistration)[0]
    $lines = & sc.exe sdshow $serviceName
    if ($LASTEXITCODE) { throw 'Could not read installed service DACL.' }
    $descriptor = [Security.AccessControl.RawSecurityDescriptor]::new(
        (@($lines | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[OGDS]:' })[0]))
    $originalDacl = $descriptor.GetSddlForm([Security.AccessControl.AccessControlSections]::Access)
    $ace = [Security.AccessControl.CommonAce]::new(
        [Security.AccessControl.AceFlags]::None, [Security.AccessControl.AceQualifier]::AccessAllowed,
        2, $account.SID, $false, $null)
    $descriptor.DiscretionaryAcl.InsertAce($descriptor.DiscretionaryAcl.Count, $ace)
    $weakDacl = $descriptor.GetSddlForm([Security.AccessControl.AccessControlSections]::Access)
    & sc.exe sdset $serviceName $weakDacl
    if ($LASTEXITCODE) { throw 'Could not set disposable weak-DACL fixture.' }
    try {
        Run-Setup $installer 'weak-service-acl-rejected' $false
        $afterWeak = @(Get-MttServiceRegistration)[0]
        if ($afterWeak.State -ne 'Running' -or $afterWeak.ProcessId -ne $beforeWeak.ProcessId) {
            throw 'Installer stopped a service with unprivileged configuration rights.'
        }
        Write-Host 'Same-path service with unsafe DACL rejected without stopping or modifying it.'
    } finally {
        & sc.exe sdset $serviceName $originalDacl
        if ($LASTEXITCODE) { throw 'Could not restore synthetic service DACL.' }
    }

    $hmac = Join-Path $cache 'hmac_key.bin'
    $cacheHash = (Get-FileHash -LiteralPath $hmac).Hash
    Run-Setup $installer 'upgrade-existing-owned-service' $true
    Assert-Installed
    if ((Get-FileHash -LiteralPath $hmac).Hash -ne $cacheHash) { throw 'Upgrade replaced the search cache authentication key.' }
    if ($stateHash -and (Get-UserStateHash $false) -ne $stateHash) { throw 'Upgrade modified the ordinary-user preferences database.' }
    Write-Host 'Same-version upgrade preserved registered service and cache.'
    if ($stateHash) { Write-Host 'Ordinary-user preference hash unchanged across upgrade.' }

    $uninstall = @(Get-ChildItem -LiteralPath $install -Filter 'unins*.exe' -File)
    if ($uninstall.Count -ne 1) { throw 'Expected one uninstaller.' }
    Run-Setup $uninstall[0].FullName 'uninstall' $true
    if (@(Get-MttServiceRegistration).Count) { throw 'Service remained after uninstall.' }
    if (Test-Path (Join-Path $install 'mtt-file-manager.exe')) { throw 'App binary remained after uninstall.' }
    if (($stateHash -and (Get-UserStateHash $false) -ne $stateHash) -or
        (Get-FileHash -LiteralPath $hmac).Hash -ne $cacheHash) {
        throw 'Uninstall destroyed user state or search-cache data.'
    }
    Write-Host 'Uninstall removed owned app/service and retained search cache.'
    if ($stateHash) { Write-Host 'Ordinary-user preference hash unchanged across uninstall.' }
    if ($stateProofError) { throw "Installer lifecycle passed, but ordinary-user state integrity/ACL proof failed: $stateProofError" }
} finally {
    if ($app -and -not $app.HasExited) { $app.Kill(); $app.WaitForExit() }
    # Only delete disposable test fixtures; the VM is discarded after tests.
    Remove-LocalUser -Name $user
    Remove-Item -LiteralPath $initial,$target -Recurse -Force
}
