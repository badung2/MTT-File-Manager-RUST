# Verified existing-to-new transition on a clean, interactive disposable runner.
param(
    [Parameter(Mandatory=$true)][string]$Installer,
    [Parameter(Mandatory=$true)][string]$PreviousInstaller,
    [Parameter(Mandatory=$true)][string]$PreviousAppSha,
    [Parameter(Mandatory=$true)][string]$ReleaseDirectory,
    [Parameter(Mandatory=$true)][ValidateSet('hidden','visible-argus','multiple')][string]$Fixture
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_ACTIONS -ne 'true'){throw 'Use only a clean disposable Windows runner.'}
$install=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'MTT File Manager'
$exe=Join-Path $install 'mtt-file-manager.exe'
$argusExe=Join-Path $install 'argus\Argus.exe'
$proof=(New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ('resident-upgrade-proof-'+$Fixture))).FullName
$state=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager\state\app_state.db'
if((Test-Path -LiteralPath $install) -or (Test-Path -LiteralPath $state) -or
    (Test-Path -LiteralPath 'C:\ProgramData\MTT-File-Manager') -or
    (Get-Service MTTFileManagerSearch -ErrorAction SilentlyContinue)){throw 'Expected a clean Windows fixture.'}
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class BdInstallerWindowProof {
    delegate bool Callback(IntPtr hwnd,IntPtr state);
    [DllImport("user32.dll")] static extern bool EnumWindows(Callback callback,IntPtr state);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern IntPtr GetProp(IntPtr hwnd,string name);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsChild(IntPtr parent,IntPtr child);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern bool PostMessage(IntPtr hwnd,uint msg,IntPtr wp,IntPtr lp);
    public static IntPtr Root(uint pid) {
        IntPtr result=IntPtr.Zero;
        EnumWindows(delegate(IntPtr hwnd,IntPtr state){
            uint owner;
            if(GetWindowThreadProcessId(hwnd,out owner)!=0 && owner==pid &&
               GetProp(hwnd,"MTT.FileManager.MainWindow")!=IntPtr.Zero) {result=hwnd;return false;}
            return true;
        },IntPtr.Zero);
        return result;
    }
    public static bool EmbeddedVisible(IntPtr root,uint pid) {
        bool found=false;
        EnumChildWindows(root,delegate(IntPtr hwnd,IntPtr state){
            uint owner;
            if(GetWindowThreadProcessId(hwnd,out owner)!=0 && owner==pid && IsWindowVisible(hwnd)){
                found=true;return false;
            }
            return true;
        },IntPtr.Zero);
        return found;
    }
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr hwnd,Callback callback,IntPtr state);
}
'@
function Wait-Value([scriptblock]$Check,[string]$Label,[int]$Seconds=30) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    do {
        $value=& $Check
        if($value){return $value}
        Start-Sleep -Milliseconds 100
    } while($clock.Elapsed.TotalSeconds -lt $Seconds)
    throw "Timed out: $Label"
}
function Find-Window([Diagnostics.Process]$Process,[bool]$Visible) {
    $hwnd=[BdInstallerWindowProof]::Root([uint32]$Process.Id)
    if($hwnd -ne [IntPtr]::Zero -and [BdInstallerWindowProof]::IsWindowVisible($hwnd) -eq $Visible){return $hwnd}
}
function Quiet-Setup([string]$Path,[string]$Label) {
    $log=Join-Path $proof ($Label+'.log')
    $proc=Start-Process -FilePath (Resolve-Path -LiteralPath $Path).Path -ArgumentList @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-',('/LOG="{0}"' -f $log)) -PassThru
    if(-not $proc.WaitForExit(180000)){ $proc.Kill(); throw "$Label Setup timed out." }
    if($proc.ExitCode -ne 0){Get-Content -LiteralPath $log -Tail 60 | Write-Host;throw "$Label exit=$($proc.ExitCode)"}
}
function Invoke-WizardUpgrade([string]$Path) {
    $log=Join-Path $proof 'interactive-upgrade.log'
    $setup=Start-Process -FilePath (Resolve-Path -LiteralPath $Path).Path -ArgumentList @('/LANG=english','/SP-','/NORESTART',('/LOG="{0}"' -f $log)) -PassThru
    $pressedInstall=$false
    $finished=$false
    $clock=[Diagnostics.Stopwatch]::StartNew()
    try {
        while(-not $setup.HasExited -and $clock.Elapsed.TotalSeconds -lt 155) {
            $family=@($setup.Id) + @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($setup.Id)" | ForEach-Object {[int]$_.ProcessId})
            $desktop=[System.Windows.Automation.AutomationElement]::RootElement
            foreach($window in $desktop.FindAll([System.Windows.Automation.TreeScope]::Children,[System.Windows.Automation.Condition]::TrueCondition)) {
                try {
                    if($window.Current.ProcessId -notin $family -or $window.Current.ClassName -ne 'TWizardForm'){continue}
                    $buttonCondition=[System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ControlTypeProperty,[System.Windows.Automation.ControlType]::Button)
                    foreach($button in $window.FindAll([System.Windows.Automation.TreeScope]::Descendants,$buttonCondition)) {
                        $name=$button.Current.Name -replace '&',''
                        if(-not $button.Current.IsEnabled -or $button.Current.IsOffscreen){continue}
                        if((-not $pressedInstall -and $name -match '^(Next\s*>?|Install)$') -or ($pressedInstall -and $name -eq 'Finish')) {
                            $invoker=$button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
                            $invoker.Invoke()
                            Write-Host "Interactive wizard: $name"
                            if($name -eq 'Install'){$pressedInstall=$true}
                            if($name -eq 'Finish'){$finished=$true}
                            break
                        }
                    }
                } catch [System.Windows.Automation.ElementNotAvailableException] {}
            }
            Start-Sleep -Milliseconds 350
        }
        if(-not $setup.HasExited){throw 'Interactive upgrade did not finish without manual app closure.'}
        if(-not $pressedInstall -or -not $finished -or $setup.ExitCode -ne 0){throw "Interactive wizard failed: Install=$pressedInstall Finish=$finished exit=$($setup.ExitCode)"}
        if(-not (Select-String -LiteralPath $log -SimpleMatch 'BD Explorer resident shutdown:' -Quiet)){throw 'No targeted resident shutdown evidence in Setup log.'}
        if(Select-String -LiteralPath $log -SimpleMatch 'forced verified unresponsive PID' -Quiet){throw 'Responsive resident upgrade unexpectedly forced an app.'}
        return [Math]::Round($clock.Elapsed.TotalMilliseconds)
    } finally {
        if(-not $setup.HasExited){$setup.Kill();$null=$setup.WaitForExit(5000)}
        if(Test-Path -LiteralPath $log){Get-Content -LiteralPath $log -Tail 40 | Write-Host}
    }
}
function Get-OwnedArgus([Diagnostics.Process]$Parent) {
    @(Get-CimInstance Win32_Process -Filter "Name='argus.exe' AND ParentProcessId=$($Parent.Id)" |
        Where-Object { $_.ExecutablePath -like "$env:ProgramData\mtt-argus-*\argus.exe" -and
            $_.CommandLine -match '(?:\s|^)--bd-explorer-embedded(?:\s|$)' } |
        ForEach-Object {Get-Process -Id $_.ProcessId -ErrorAction SilentlyContinue})
}
function Assert-Prefs([bool]$Seed) {
    $env:BD_UPGRADE_PROBE_STATE=$state
    $env:BD_UPGRADE_PROBE_PIN=$folder
    $env:BD_UPGRADE_PROBE_SEED=[int]$Seed
    $env:BD_UPGRADE_PROBE_MULTI=[int]($Fixture -eq 'multiple')
    @'
import os, sqlite3
from pathlib import Path
p=Path(os.environ['BD_UPGRADE_PROBE_STATE'])
folder=os.environ['BD_UPGRADE_PROBE_PIN']
multi='true' if os.environ['BD_UPGRADE_PROBE_MULTI']=='1' else 'false'
resident='false' if multi=='true' else 'true'
if os.environ['BD_UPGRADE_PROBE_SEED']=='1':
    p.parent.mkdir(parents=True,exist_ok=True)
    with sqlite3.connect(p) as db:
        db.execute('CREATE TABLE IF NOT EXISTS user_preferences (key TEXT PRIMARY KEY,value TEXT)')
        db.execute('CREATE TABLE IF NOT EXISTS pinned_folders (path TEXT PRIMARY KEY,display_name TEXT NOT NULL,position INTEGER NOT NULL DEFAULT 0)')
        db.executemany('INSERT OR REPLACE INTO user_preferences VALUES (?,?)', [('minimize_to_tray',resident),('allow_multiple_instances',multi),('installer_upgrade_probe','keep-me')])
        db.execute('INSERT OR REPLACE INTO pinned_folders VALUES (?,?,?)',(folder,'Installer proof favorite',0))
else:
    with sqlite3.connect(p.as_uri()+'?mode=ro',uri=True) as db:
        assert db.execute("SELECT value FROM user_preferences WHERE key='installer_upgrade_probe'").fetchone()==('keep-me',)
        assert db.execute("SELECT value FROM user_preferences WHERE key='minimize_to_tray'").fetchone()==(resident,)
        assert db.execute("SELECT display_name FROM pinned_folders WHERE path=?",(folder,)).fetchone()==('Installer proof favorite',)
'@ | & python.exe '-'
    if($LASTEXITCODE){throw 'Existing user preferences/favorite were not preserved.'}
}
$folder=(New-Item -ItemType Directory -Path (Join-Path $proof 'ExistingFavorite')).FullName
$old=@()
$owned=@()
$control=$null
$other=$null
$new=$null
try {
    Quiet-Setup $PreviousInstaller 'install-previous'
    if((Get-FileHash -LiteralPath $exe).Hash -ne $PreviousAppSha){throw 'Previous app identity mismatch.'}
    Assert-Prefs $true
    $controlDir=(New-Item -ItemType Directory -Path (Join-Path $proof 'Standalone')).FullName
    Copy-Item -LiteralPath $argusExe -Destination $controlDir
    $control=Start-Process -FilePath (Join-Path $controlDir 'Argus.exe') -ArgumentList @('--identifier',('dev.argus.installerprobe.'+[Guid]::NewGuid().ToString('N')),'--opaque-window','--hidden') -WorkingDirectory $controlDir -PassThru
    $unrelatedPath=Join-Path $controlDir 'mtt-file-manager.exe'
    Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\ping.exe') -Destination $unrelatedPath
    $other=Start-Process -FilePath $unrelatedPath -ArgumentList @('-t','127.0.0.1') -WindowStyle Hidden -PassThru
    $argsOld=if($Fixture -eq 'visible-argus'){@('--task-manager')}else{@('--open-folder',('"{0}"' -f $folder))}
    $old+=Start-Process -FilePath $exe -ArgumentList $argsOld -WorkingDirectory $install -PassThru
    if($Fixture -eq 'multiple'){
        $null=Wait-Value { Find-Window $old[0] $true } 'first installed window' 55
        $second=(New-Item -ItemType Directory -Path (Join-Path $proof 'SecondWindow')).FullName
        $old+=Start-Process -FilePath $exe -ArgumentList @('--open-folder',('"{0}"' -f $second)) -WorkingDirectory $install -PassThru
    }
    foreach($instance in $old) {
        $hwnd=Wait-Value { Find-Window $instance $true } 'visible installed window' 55
        $argus=Wait-Value { Get-OwnedArgus $instance } 'owned pinned Argus process' 25
        $owned+=@($argus)
        if($Fixture -eq 'visible-argus'){
            $null=Wait-Value { [BdInstallerWindowProof]::EmbeddedVisible($hwnd,[uint32]$argus.Id) } 'real visible Argus child' 20
        }
        if($Fixture -eq 'hidden') {
            if(-not [BdInstallerWindowProof]::PostMessage($hwnd,0x10,[IntPtr]::Zero,[IntPtr]::Zero)){throw 'Native X failed.'}
            $null=Wait-Value { Find-Window $instance $false } 'same-PID resident hidden after X' 12
        }
    }
    if($control.HasExited -or $other.HasExited){throw 'An unrelated-process positive control did not initialize.'}
    foreach($instance in $old+$owned){if($instance.HasExited){throw 'Existing app or owned Argus exited before upgrade.'}}
    $upgradeMs=Invoke-WizardUpgrade $Installer
    foreach($instance in $old+$owned){if(-not $instance.WaitForExit(5000)){throw "Existing owned process survived upgrade: $($instance.Id)"}}
    if($control.HasExited -or $other.HasExited){throw 'Upgrade closed an unrelated process.'}
    foreach($name in @('mtt-file-manager.exe','mtt-search-service.exe','pdfium.dll')){
        if((Get-FileHash -LiteralPath (Join-Path $install $name)).Hash -ne
            (Get-FileHash -LiteralPath (Join-Path $ReleaseDirectory $name)).Hash){throw "New installed bytes mismatch: $name"}
    }
    if((Get-Service MTTFileManagerSearch).Status -ne 'Running'){throw 'Installed search service did not restart.'}
    Assert-Prefs $false
    $new=Start-Process -FilePath $exe -ArgumentList @('--open-folder',('"{0}"' -f $folder)) -WorkingDirectory $install -PassThru
    $null=Wait-Value { Find-Window $new $true } 'upgraded installed window' 55
    $null=Wait-Value { Get-OwnedArgus $new } 'upgraded pinned Argus' 25
    $guard=Join-Path $install 'search_service_guard.ps1'
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $guard -Phase CloseResident -InstallDirectory $install -ExpectedServiceSha256 (Get-FileHash -LiteralPath (Join-Path $install 'mtt-search-service.exe')).Hash
    if($LASTEXITCODE -ne 0 -or -not $new.WaitForExit(5000)){throw 'Could not close the newly installed app for test cleanup.'}
    $uninstall=@(Get-ChildItem -LiteralPath $install -Filter 'unins*.exe' -File)
    if($uninstall.Count -ne 1){throw 'Expected one new uninstaller.'}
    Quiet-Setup $uninstall[0].FullName 'uninstall'
    if((Get-Service MTTFileManagerSearch -ErrorAction SilentlyContinue) -or (Test-Path -LiteralPath $exe)){
        throw 'Uninstall left app or search service.'
    }
    Assert-Prefs $false
    if($control.HasExited -or $other.HasExited){throw 'An unrelated process did not survive installer lifecycle.'}
    [ordered]@{Fixture=$Fixture;WizardMs=$upgradeMs;ExistingAppPids=@($old.Id);OwnedArgusPids=@($owned.Id);
        OldAppSha=$PreviousAppSha;NewAppSha=(Get-FileHash -LiteralPath (Join-Path $ReleaseDirectory 'mtt-file-manager.exe')).Hash;
        StandaloneArgusSurvived=$true;UnrelatedSameNameSurvived=$true;PreferencesAndFavoritePreserved=$true;UninstallPassed=$true} |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $proof 'verified.json') -Encoding UTF8
} finally {
    foreach($p in @($old)+@($owned)+@($new,$control,$other)){
        if($p -and -not $p.HasExited){$p.Kill();$null=$p.WaitForExit(5000)}
    }
}
