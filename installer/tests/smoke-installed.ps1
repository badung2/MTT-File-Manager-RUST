# Privileged install/uninstall tests are restricted to a clean disposable CI VM.
param(
    [Parameter(Mandatory=$true)][string]$Installer,
    [Parameter(Mandatory=$true)][string]$ReleaseDirectory,
    [Parameter(Mandatory=$true)][switch]$DisposableCi,
    [switch]$LifecycleOnly
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (-not $DisposableCi -or $env:GITHUB_ACTIONS -ne 'true') { throw 'Run only in a disposable GitHub Actions VM.' }
$serviceName = 'MTTFileManagerSearch'
function Get-MttServiceRegistration { @(Get-CimInstance Win32_Service -Filter "Name='$serviceName'") }
$install = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'BD Explorer'
$legacyInstall = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'MTT File Manager'
$cache = 'C:\ProgramData\MTT-File-Manager'
$installer = (Resolve-Path -LiteralPath $Installer).Path
$release = (Resolve-Path -LiteralPath $ReleaseDirectory).Path
$logs = (New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ('mtt-installer-' + [guid]::NewGuid().ToString('N')))).FullName
if (@(Get-MttServiceRegistration).Count -or (Test-Path -LiteralPath $install) -or (Test-Path -LiteralPath $legacyInstall) -or (Test-Path -LiteralPath $cache)) {
    throw 'Expected a clean VM without an existing MTT product or search service/cache.'
}
function Run-Setup([string]$Path,[string]$Label,[bool]$Success,[string[]]$Extra=@()) {
    $log = Join-Path $logs ($Label+'.log')
    $arguments = @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-',('/LOG="{0}"' -f $log))
    if ($Path -eq $installer) { $arguments += '/LANG=korean' }
    $arguments += $Extra
    $p = Start-Process -FilePath $Path -ArgumentList $arguments -PassThru
    if (-not $p.WaitForExit(240000)) { $p.Kill(); throw "$Label timed out." }
    if (($p.ExitCode -eq 0) -ne $Success) {
        if (Test-Path $log) { Get-Content -LiteralPath $log -Tail 90 | Write-Host }
        throw "$Label unexpected installer exit: $($p.ExitCode)"
    }
    if (-not $Success -and (Test-Path $log)) { Get-Content -LiteralPath $log -Tail 15 | Write-Host }
    Write-Host "$Label exit $($p.ExitCode)"
}
$customPath=Join-Path $env:RUNNER_TEMP ('BD-Unsupported-Dir-'+[Guid]::NewGuid().ToString('N'))
Run-Setup $installer 'unprotected-custom-dir-rejected' $false @('/DIR="'+$customPath+'"')
if ((Test-Path -LiteralPath (Join-Path $customPath 'BDExplorer.exe')) -or (Test-Path -LiteralPath $install) -or @(Get-MttServiceRegistration).Count) {throw 'Custom directory refusal changed product/service state.'}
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
        (Test-Path (Join-Path $install 'BDExplorer.exe'))) {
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
        $s[0].StartName -ne 'LocalSystem' -or $s[0].PathName -ne ('"' + (Join-Path $install 'BDExplorerSearchService.exe') + '"')) {
        throw 'Expected protected LocalSystem automatic search service is not running.'
    }
    if ($s[0].DisplayName -ne 'BD Explorer Search Indexer') { throw 'Installed search service display label does not show BD Explorer.' }
    foreach ($pair in @(@('BDExplorer.exe','mtt-file-manager.exe'),@('BDExplorerSearchService.exe','mtt-search-service.exe'),@('pdfium.dll','pdfium.dll'))) {
        if ((Get-FileHash (Join-Path $install $pair[0])).Hash -ne (Get-FileHash (Join-Path $release $pair[1])).Hash) {
            throw "Installed binary does not match verified build: $($pair[0])"
        }
    }
    if ((Test-Path -LiteralPath $legacyInstall) -or (Test-Path -LiteralPath (Join-Path $install 'mtt-file-manager.exe')) -or
        (Test-Path -LiteralPath (Join-Path $install 'mtt-search-service.exe'))) {throw 'Clean install exposed a legacy layout.'}
    $versionInfo = [Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $install 'BDExplorer.exe'))
    $serviceVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $install 'BDExplorerSearchService.exe'))
    if ($versionInfo.ProductName -ne 'BD Explorer' -or $versionInfo.FileDescription -ne 'BD Explorer' -or
        $versionInfo.CompanyName -ne 'BD Explorer' -or $versionInfo.OriginalFilename -ne 'BDExplorer.exe' -or
        $serviceVersion.CompanyName -ne 'BD Explorer' -or $serviceVersion.OriginalFilename -ne 'BDExplorerSearchService.exe') {
        throw 'Installed Windows product metadata does not show BD Explorer.'
    }
    $entry = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{E3A9F1B2-7C4D-4E5F-8A1B-2C3D4E5F6A7B}_is1'
    $entryInfo=Get-ItemProperty -LiteralPath $entry
    if ($entryInfo.DisplayName -notlike 'BD Explorer*' -or $entryInfo.Publisher -ne 'BD Explorer' -or
        $entryInfo.InstallLocation.TrimEnd('\') -ine $install) {
        throw 'Installer did not preserve the uninstall identity with the new BD Explorer display name.'
    }
    $commonPrograms = [Environment]::GetFolderPath('CommonPrograms')
    $commonLink = Join-Path $commonPrograms 'BD Explorer\BD Explorer.lnk'
    if (-not (Test-Path -LiteralPath $commonLink) -or (New-Object -ComObject WScript.Shell).CreateShortcut($commonLink).TargetPath -ine (Join-Path $install 'BDExplorer.exe')) { throw 'BD Explorer Start menu shortcut does not point to renamed app.' }
    if (Test-Path (Join-Path $install 'libmpv-2.dll')) { throw 'Unverified libmpv was bundled.' }
    . (Join-Path $PSScriptRoot '../verify-argus-staging.ps1')
    $null = Get-VerifiedArgusBundle (Join-Path $install 'argus')
    Write-Host "Installed app, Argus and service hashes, offline Argus source/notices, LocalSystem account, protected image path, automatic start, and running status verified. PID $($s[0].ProcessId)."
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
$public = [Environment]::GetFolderPath('CommonDocuments')
$initial = (New-Item -ItemType Directory -Path (Join-Path $public ('MTT-Start-'+[guid]::NewGuid().ToString('N')))).FullName
$testName = 'MTTIndexProbe-'+[guid]::NewGuid().ToString('N').Substring(0,12)
$target = (New-Item -ItemType Directory -Path (Join-Path $public $testName)).FullName
[IO.File]::WriteAllText((Join-Path $target 'indexed-ordinary-user.txt'),'synthetic fixture')
$app = $null
try {
    $appArgs = @{FilePath=(Join-Path $install 'BDExplorer.exe');
        ArgumentList=@('--open-folder',('"{0}"' -f $initial)); WorkingDirectory=$install; PassThru=$true}
    # Windows PowerShell 5.1 wraps the expected launch failure in an
    # InvalidOperationException and can discard the original Win32 error.
    # Call the same Win32 API directly to verify the numeric result, not a
    # localized message. A wrongly accepted process is suspended and cleaned
    # up before any application code can run.
    Add-Type @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security;
public static class MttElevationProbe {
    [StructLayout(LayoutKind.Sequential)]
    private struct StartupInfo {
        public uint size;
        public IntPtr reserved, desktop, title;
        public uint x,y,xSize,ySize,xChars,yChars,fill,flags;
        public ushort showWindow,reservedSize;
        public IntPtr reservedBytes,input,output,error;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessInfo {
        public IntPtr process,thread;
        public uint processId,threadId;
    }
    [DllImport("advapi32.dll",EntryPoint="CreateProcessWithLogonW",CharSet=CharSet.Unicode,SetLastError=true)]
    private static extern bool CreateProcessWithLogon(
        string user,string domain,IntPtr password,uint logonFlags,string application,
        IntPtr commandLine,uint creationFlags,IntPtr environment,string workingDirectory,
        ref StartupInfo startup,out ProcessInfo info);
    [DllImport("kernel32.dll",SetLastError=true)]
    private static extern bool TerminateProcess(IntPtr process,uint exitCode);
    [DllImport("kernel32.dll")]
    private static extern uint WaitForSingleObject(IntPtr handle,uint timeout);
    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr handle);

    public static int TryCreate(string user,string domain,SecureString secret,string exe,string directory) {
        IntPtr password=Marshal.SecureStringToGlobalAllocUnicode(secret);
        try {
            var startup=new StartupInfo();
            startup.size=(uint)Marshal.SizeOf(typeof(StartupInfo));
            ProcessInfo info;
            // LOGON_WITH_PROFILE, CREATE_SUSPENDED, exact application name.
            if (!CreateProcessWithLogon(user,domain,password,1,exe,IntPtr.Zero,4,
                    IntPtr.Zero,directory,ref startup,out info))
                return Marshal.GetLastWin32Error();
            try {
                if(!TerminateProcess(info.process,1)) throw new Win32Exception(Marshal.GetLastWin32Error());
                if(WaitForSingleObject(info.process,10000)!=0)
                    throw new InvalidOperationException("Unexpectedly accepted suspended fixture did not terminate.");
            } finally {
                CloseHandle(info.thread);
                CloseHandle(info.process);
            }
            return 0;
        } finally {
            Marshal.ZeroFreeGlobalAllocUnicode(password);
        }
    }
}
'@
    $launchError = [MttElevationProbe]::TryCreate($user,$env:COMPUTERNAME,$secret,$appArgs.FilePath,$install)
    if ($launchError -ne 740) {
        throw "Expected ERROR_ELEVATION_REQUIRED (740) for the verified standard-user account; Win32 returned $launchError."
    }
    Write-Host 'Standard-user CreateProcessWithLogonW failed with ERROR_ELEVATION_REQUIRED (740).'

    # This lifecycle fixture tests real X/upgrade cleanup, not the default
    # resident behavior (covered by the separate actual installed Argus proof).
    $env:BD_INSTALLER_EXIT_PROFILE=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager/state/app_state.db'
    $seedExit=@'
import os,sqlite3
from pathlib import Path
p=Path(os.environ['BD_INSTALLER_EXIT_PROFILE']); p.parent.mkdir(parents=True,exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute('CREATE TABLE IF NOT EXISTS user_preferences (key TEXT PRIMARY KEY, value TEXT)')
    db.execute("INSERT OR REPLACE INTO user_preferences VALUES ('minimize_to_tray','false')")
'@
    $seedExit | & python.exe '-'
    if ($LASTEXITCODE) { throw 'Could not seed installer exit-mode test profile.' }
    $app = Start-Process @appArgs
    & (Join-Path $PSScriptRoot 'search-installed-ui.ps1') -AppId $app.Id -SearchName $testName -ExpectedFolder $target -ExpectElevated
    $null = $app.CloseMainWindow()
    if (-not $app.WaitForExit(12000)) { $app.Kill(); $app.WaitForExit() }
    if (-not $LifecycleOnly) {
        $argusProof = Join-Path $PSScriptRoot '../../tools/windows-ui-check/argus-tab-smoke.ps1'
        & $argusProof -Candidate $appArgs.FilePath -Mode installed -BaselineCandidate (Join-Path $release 'mtt-file-manager.exe')
    } else {
        Write-Host 'Installer lifecycle only; run argus-installed-only.ps1 separately on a fresh disposable runner for installed Argus desktop proof.'
    }
    $userState = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager/state/app_state.db'
    # Verify a standard-user token cannot modify the elevated application's
    # installation directory, without changing process or filesystem policy.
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
    public static void AssertProtected(string user,string domain,SecureString secret,string blockedWrite) {
        IntPtr password=Marshal.SecureStringToGlobalAllocUnicode(secret), token=IntPtr.Zero;
        try {
            if(!LogonUser(user,domain,password,2,0,out token)) throw new Win32Exception(Marshal.GetLastWin32Error());
            using(WindowsImpersonationContext context=WindowsIdentity.Impersonate(token)) {
                bool refused=false;
                try { using(var stream=new FileStream(blockedWrite,FileMode.CreateNew,FileAccess.Write,FileShare.None)) {} }
                catch(UnauthorizedAccessException) { refused=true; }
                if(!refused) throw new IOException("Unexpected ordinary-user write in protected installation directory.");
            }
        } finally {
            if(token!=IntPtr.Zero) CloseHandle(token);
            Marshal.ZeroFreeGlobalAllocUnicode(password);
        }
    }
}
'@
    $blockedPath = Join-Path $install ('unauthorized-fixture-'+[guid]::NewGuid().ToString('N')+'.txt')
    [MttOrdinaryStateProbe]::AssertProtected($user,$env:COMPUTERNAME,$secret,$blockedPath)
    Write-Host 'Standard user cannot write to the protected installation directory.'
    $stateHash = (Get-FileHash -LiteralPath $userState -Algorithm SHA256).Hash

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
    if ($stateHash -and (Get-FileHash -LiteralPath $userState -Algorithm SHA256).Hash -ne $stateHash) { throw 'Upgrade modified the existing preferences database.' }
    Write-Host 'Same-version upgrade preserved registered service and cache.'
    if ($stateHash) { Write-Host 'Existing preference hash unchanged across upgrade.' }

    $uninstall = @(Get-ChildItem -LiteralPath $install -Filter 'unins*.exe' -File)
    if ($uninstall.Count -ne 1) { throw 'Expected one uninstaller.' }
    Run-Setup $uninstall[0].FullName 'uninstall' $true
    if (Test-Path (Join-Path $install 'argus/Argus.exe')) { throw 'Bundled Argus executable remained after uninstall.' }
    if (@(Get-MttServiceRegistration).Count) { throw 'Service remained after uninstall.' }
    if (Test-Path (Join-Path $install 'BDExplorer.exe')) { throw 'App binary remained after uninstall.' }
    if (($stateHash -and (Get-FileHash -LiteralPath $userState -Algorithm SHA256).Hash -ne $stateHash) -or
        (Get-FileHash -LiteralPath $hmac).Hash -ne $cacheHash) {
        throw 'Uninstall destroyed user state or search-cache data.'
    }
    Write-Host 'Uninstall removed owned app/service and retained search cache.'
    if ($stateHash) { Write-Host 'Existing preference hash unchanged across uninstall.' }
} finally {
    if ($app -and -not $app.HasExited) { $app.Kill(); $app.WaitForExit() }
    # Only delete disposable test fixtures; the VM is discarded after tests.
    Remove-LocalUser -Name $user
    Remove-Item -LiteralPath $initial,$target -Recurse -Force
}
