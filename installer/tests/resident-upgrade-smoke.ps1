# Verified existing-to-new transition on a clean, interactive disposable runner.
param(
    [Parameter(Mandatory=$true)][string]$Installer,
    [Parameter(Mandatory=$true)][string]$PreviousInstaller,
    [Parameter(Mandatory=$true)][string]$PreviousAppSha,
    [Parameter(Mandatory=$true)][string]$ReleaseDirectory,
    [Parameter(Mandatory=$true)][ValidateSet('hidden','visible-argus','multiple')][string]$Fixture,
    [ValidateSet('Legacy','Branded')][string]$PreviousLayout='Legacy'
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_ACTIONS -ne 'true'){throw 'Use only a clean disposable Windows runner.'}
$programFiles=[Environment]::GetFolderPath('ProgramFiles')
$legacyInstall=Join-Path $programFiles 'MTT File Manager'
$install=Join-Path $programFiles 'BD Explorer'
$exe=Join-Path $install 'BDExplorer.exe'
$serviceExe=Join-Path $install 'BDExplorerSearchService.exe'
$fromLegacy=$PreviousLayout -eq 'Legacy'
$previousInstall=if($fromLegacy){$legacyInstall}else{$install}
$previousExe=if($fromLegacy){Join-Path $previousInstall 'mtt-file-manager.exe'}else{$exe}
$previousServiceExe=if($fromLegacy){Join-Path $previousInstall 'mtt-search-service.exe'}else{$serviceExe}
$previousArgusExe=Join-Path $previousInstall 'argus\Argus.exe'
$entry='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{E3A9F1B2-7C4D-4E5F-8A1B-2C3D4E5F6A7B}_is1'
$cache='C:\ProgramData\MTT-File-Manager'
$hmac=Join-Path $cache 'hmac_key.bin'
$proof=(New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ('resident-upgrade-proof-'+$Fixture))).FullName
$state=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager\state\app_state.db'
if((Test-Path -LiteralPath $install) -or (Test-Path -LiteralPath $legacyInstall) -or (Test-Path -LiteralPath $entry) -or (Test-Path -LiteralPath $state) -or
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
    public static uint Pid(IntPtr hwnd) {uint pid;return GetWindowThreadProcessId(hwnd,out pid)==0?0:pid;}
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
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string className,string title);
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X,Y; }
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT point);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags,uint dx,uint dy,int data,UIntPtr extra);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk,byte scan,uint flags,UIntPtr extra);
    public static bool ClickTaskbar(IntPtr taskbar,int x,int y,bool right) {
        var target=WindowFromPoint(new POINT { X=x,Y=y });
        if(target!=taskbar&&!IsChild(taskbar,target))return false;
        if(!SetCursorPos(x,y))return false;
        System.Threading.Thread.Sleep(80);
        target=WindowFromPoint(new POINT { X=x,Y=y });
        if(target!=taskbar&&!IsChild(taskbar,target))return false;
        mouse_event(right?8u:2u,0,0,0,UIntPtr.Zero);
        mouse_event(right?16u:4u,0,0,0,UIntPtr.Zero);
        return true;
    }
    [StructLayout(LayoutKind.Sequential)] struct RECT {public int Left,Top,Right,Bottom;}
    [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd,out RECT rect);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr hwnd,uint flag);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr hwnd,System.Text.StringBuilder text,int max);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd,System.Text.StringBuilder text,int max);
    static string Text(IntPtr hwnd,bool cls){
        var text=new System.Text.StringBuilder(256);
        if(cls)GetClassName(hwnd,text,text.Capacity);else GetWindowText(hwnd,text,text.Capacity);
        return text.ToString();
    }
    static bool WizardAction(string name,bool installed){
        return installed?name=="Finish":name=="Next"||name=="Next>"||name=="Next >"||name=="Install";
    }
    public static string ClickNativeWizardAction(IntPtr wizard,uint expectedPid,bool installed){
        // UIA on some hidden-resident fixtures returns a wizard with no
        // descendants. Only click an actual visible, enabled Inno button
        // belonging to the exact owned and foreground wizard HWND.
        if(Pid(wizard)!=expectedPid||Text(wizard,true)!="TWizardForm"||
            GetForegroundWindow()!=wizard||!IsWindowVisible(wizard))return "";
        var candidates=new System.Collections.Generic.List<IntPtr>();
        EnumChildWindows(wizard,delegate(IntPtr child,IntPtr unused){
            string cls=Text(child,true),name=Text(child,false).Replace("&","").Trim();
            if(Pid(child)==expectedPid&&GetAncestor(child,2)==wizard&&IsWindowEnabled(child)&&IsWindowVisible(child)&&
                (cls=="TNewButton"||cls=="TButton"||cls=="Button")&&WizardAction(name,installed))
                candidates.Add(child);
            return true;
        },IntPtr.Zero);
        if(candidates.Count!=1)return "";
        IntPtr button=candidates[0];RECT rect;
        if(!GetWindowRect(button,out rect)||rect.Right<=rect.Left||rect.Bottom<=rect.Top)return "";
        int x=(rect.Left+rect.Right)/2,y=(rect.Top+rect.Bottom)/2;
        IntPtr hit=WindowFromPoint(new POINT{X=x,Y=y});
        if(hit!=button&&!IsChild(button,hit))return "";
        string action=Text(button,false).Replace("&","").Trim();
        if(!SetCursorPos(x,y))return "";
        System.Threading.Thread.Sleep(50);
        hit=WindowFromPoint(new POINT{X=x,Y=y});
        if((hit!=button&&!IsChild(button,hit))||GetForegroundWindow()!=wizard||Pid(button)!=expectedPid||
            !IsWindowEnabled(button)||!IsWindowVisible(button)||!WizardAction(Text(button,false).Replace("&","").Trim(),installed))return "";
        mouse_event(2,0,0,0,UIntPtr.Zero);mouse_event(4,0,0,0,UIntPtr.Zero);
        return action;
    }
    public static void Escape() {keybd_event(27,0,0,UIntPtr.Zero);keybd_event(27,0,2,UIntPtr.Zero);}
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
# All registry writes below are synthetic, current-user-only fixture rows.
# Preserve the exact actual previous registry values even when a proof fails.
$registryProbes=[Collections.Generic.List[object]]::new()
$hkcu=[Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::CurrentUser,[Microsoft.Win32.RegistryView]::Registry64)
function Probe-Value([string]$Text,[string]$Kind='String') {
    [pscustomobject]@{Present=$true;Text=$Text;Kind=$Kind}
}
function Missing-ProbeValue {
    [pscustomobject]@{Present=$false;Text=$null;Kind=$null}
}
function Read-ProbeValue([string]$Key,[string]$Name) {
    $rk=$hkcu.OpenSubKey($Key)
    if(-not $rk){return Missing-ProbeValue}
    try {
        if($Name -notin $rk.GetValueNames()){return Missing-ProbeValue}
        [pscustomobject]@{Present=$true;Text=$rk.GetValue($Name,$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames);Kind=$rk.GetValueKind($Name).ToString()}
    } finally {$rk.Dispose()}
}
function Write-ProbeValue([string]$Key,[string]$Name,$Value) {
    $rk=if($Value.Present){$hkcu.CreateSubKey($Key)}else{$hkcu.OpenSubKey($Key,$true)}
    if(-not $rk){return}
    try {
        if($Value.Present){$rk.SetValue($Name,$Value.Text,[Microsoft.Win32.RegistryValueKind]$Value.Kind)}
        else{$rk.DeleteValue($Name,$false)}
    } finally {$rk.Dispose()}
}
function Add-ProbeValue([string]$Key,[string]$Name,$Old,$Upgraded,$Restored) {
    $registryProbes.Add([pscustomobject]@{Key=$Key;Name=$Name;ActualOriginal=(Read-ProbeValue $Key $Name);Old=$Old;Upgraded=$Upgraded;Restored=$Restored})
    Write-ProbeValue $Key $Name $Old
}
function Assert-ProbeValues([ValidateSet('Old','Upgraded','Restored')][string]$Phase) {
    foreach($row in $registryProbes){
        $actual=Read-ProbeValue $row.Key $row.Name
        $expected=$row.$Phase
        if($actual.Present -ne $expected.Present -or ($actual.Present -and ($actual.Kind -cne $expected.Kind -or $actual.Text -cne $expected.Text))){
            throw "Shell registry $Phase mismatch: $($row.Key) [$($row.Name)] expected=$($expected|ConvertTo-Json -Compress) actual=$($actual|ConvertTo-Json -Compress)"
        }
    }
    Write-Host "Actual HKCU $Phase shell fixture: $($registryProbes.Count) exact value checks passed."
}
function Seed-LegacyShellIntegration {
    $missing=Missing-ProbeValue
    $statePrefix='Software\MTT-File-Manager\ShellIntegration\DefaultFolders'
    $network='CLSID\{0AFACED1-E828-11D1-9187-B532F1E9575D}'
    $winKey='Software\Classes\CLSID\{52205fd8-5dfb-447d-801a-d0b52f2e83e1}\shell\opennewwindow\command'
    $winState='Software\MTT-File-Manager\ShellIntegration\WinE'
    # Match the previous release's canonical native Open algorithm, including
    # Had/Type backups, not merely a pathname in a synthetic custom registry key.
    foreach($class in @('Directory','Drive',$network)){
        $st=$statePrefix+'\'+$class
        if((Read-ProbeValue $st 'OpenOwner').Present){throw "Unexpected preexisting shell owner: $class"}
    }
    if((Read-ProbeValue $winState 'Command').Present){throw 'Unexpected preexisting Win+E owner.'}
    foreach($class in @('Directory','Drive',$network)){
        $sh='Software\Classes\'+$class+'\shell';$op=$sh+'\open';$cmd=$op+'\command';$st=$statePrefix+'\'+$class
        $oldCommand=if($class -eq $network){'"{0}" --open-network-location "%1"' -f $previousExe}else{'"{0}" --open-folder "%1\."' -f $previousExe}
        $newCommand=if($class -eq $network){'"{0}" --open-network-location "%1"' -f $exe}else{'"{0}" --open-folder "%1\."' -f $exe}
        $oldValue=Probe-Value $oldCommand;$newValue=Probe-Value $newCommand
        $previousDefault=if($class -eq 'Drive'){$missing}else{Probe-Value 'explore'}
        Add-ProbeValue $sh '' (Probe-Value 'open') (Probe-Value 'open') $previousDefault
        $hadDefault=Probe-Value $(if($previousDefault.Present){'1'}else{'0'})
        $previousDefaultBackup=Probe-Value $(if($previousDefault.Present){$previousDefault.Text}else{''})
        Add-ProbeValue $st 'HadDefault' $hadDefault $hadDefault $missing
        Add-ProbeValue $st 'PreviousDefault' $previousDefaultBackup $previousDefaultBackup $missing
        Add-ProbeValue $st 'OpenOwner' $oldValue $newValue $missing
        $originalDelegate=if($class -eq 'Drive'){$missing}else{Probe-Value '{11dbb47c-a525-400b-9e80-a54615a090c0}'}
        $originalPosition=if($class -eq 'Directory'){Probe-Value 'Bottom'}else{$missing}
        $originalIcon=if($class -eq 'Drive'){$missing}else{Probe-Value '%SystemRoot%\explorer.exe,0' 'ExpandString'}
        foreach($v in @(
            @{Key=$cmd;Name='';Backup='OpenCommand';Had='HadOpenCommand';Original=(Probe-Value '"%SystemRoot%\explorer.exe" "%1"' 'ExpandString');Old=$oldValue;New=$newValue},
            @{Key=$cmd;Name='DelegateExecute';Backup='OpenDelegate';Had='HadOpenDelegate';Original=$originalDelegate;Old=(Probe-Value '');New=(Probe-Value '')},
            @{Key=$op;Name='Icon';Backup='OpenIcon';Had='HadOpenIcon';Original=$originalIcon;Old=(Probe-Value $previousExe);New=(Probe-Value $exe)},
            @{Key=$op;Name='MultiSelectModel';Backup='OpenSelection';Had='HadOpenSelection';Original=(Probe-Value 'Player');Old=(Probe-Value 'Document');New=(Probe-Value 'Document')},
            @{Key=$op;Name='Position';Backup='OpenPosition';Had='HadOpenPosition';Original=$originalPosition;Old=(Probe-Value 'Top');New=(Probe-Value 'Top')}
        )){
            $had=Probe-Value $(if($v.Original.Present){'1'}else{'0'})
            $back=Probe-Value $(if($v.Original.Present){$v.Original.Text}else{''})
            $type=Probe-Value $(if($v.Original.Kind -eq 'ExpandString'){'expand'}else{'string'})
            Add-ProbeValue $v.Key $v.Name $v.Old $v.New $v.Original
            Add-ProbeValue $st $v.Backup $back $back $missing
            Add-ProbeValue $st $v.Had $had $had $missing
            Add-ProbeValue $st ('Type'+$v.Backup) $type $type $missing
        }
        $unrelated=Probe-Value ('unrelated-native-open-'+$class)
        Add-ProbeValue $st 'BDUpgradeProofUnrelated' $unrelated $unrelated $unrelated
        Add-ProbeValue $op 'BDUpgradeProofUnrelated' $unrelated $unrelated $unrelated
    }
    $oldWin=Probe-Value ('"{0}"' -f $previousExe);$newWin=Probe-Value ('"{0}"' -f $exe)
    $originalWin=Probe-Value ('"{0}"' -f (Join-Path $env:SystemRoot 'explorer.exe'))
    Add-ProbeValue $winKey '' $oldWin $newWin $originalWin
    Add-ProbeValue $winKey 'DelegateExecute' (Probe-Value '') (Probe-Value '') $missing
    Add-ProbeValue $winState 'Command' $oldWin $newWin $missing
    Add-ProbeValue $winState 'PreviousDefault' $originalWin $originalWin $missing
    Add-ProbeValue $winState 'HadDefault' (Probe-Value '1') (Probe-Value '1') $missing
    Add-ProbeValue $winState 'PreviousDelegateExecute' (Probe-Value '') (Probe-Value '') $missing
    Add-ProbeValue $winState 'HadDelegateExecute' (Probe-Value '0') (Probe-Value '0') $missing
    $unrelated=Probe-Value 'unrelated-wine-keep-me'
    Add-ProbeValue $winState 'BDUpgradeProofUnrelated' $unrelated $unrelated $unrelated
    Add-ProbeValue $winKey 'BDUpgradeProofUnrelated' $unrelated $unrelated $unrelated
    Assert-ProbeValues Old
}
function Assert-OneAppsEntry([string]$ExpectedDirectory,[string]$ExpectedUninstaller,[bool]$Gone=$false) {
    $appId='{E3A9F1B2-7C4D-4E5F-8A1B-2C3D4E5F6A7B}_is1'
    $entries=@()
    foreach($scope in @(@('LocalMachine','Registry64'),@('LocalMachine','Registry32'),@('CurrentUser','Registry64'))){
        $root=[Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]$scope[0],[Microsoft.Win32.RegistryView]$scope[1])
        try {
            $uninstallRoot=$root.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
            if(-not $uninstallRoot){continue}
            try {
                foreach($name in $uninstallRoot.GetSubKeyNames()){
                    $item=$uninstallRoot.OpenSubKey($name)
                    if(-not $item){continue}
                    try {
                        $display=[string]$item.GetValue('DisplayName','')
                        $location=([string]$item.GetValue('InstallLocation','')).TrimEnd('\')
                        if($name -ieq $appId -or $display -in @('BD Explorer','MTT File Manager') -or $location -in @($previousInstall,$install)){
                            $entries+=[pscustomobject]@{Key=$name;Hive=$scope[0];View=$scope[1];Location=$location;Uninstall=[string]$item.GetValue('UninstallString','');Quiet=[string]$item.GetValue('QuietUninstallString','')}
                        }
                    } finally {$item.Dispose()}
                }
            } finally {$uninstallRoot.Dispose()}
        } finally {$root.Dispose()}
    }
    if($Gone){if($entries.Count){throw 'An Apps entry survived uninstall.'};return}
    $exact='"'+$ExpectedUninstaller+'"'
    if($entries.Count -ne 1 -or $entries[0].Key -ine $appId -or $entries[0].Hive -ne 'LocalMachine' -or $entries[0].Location -ine $ExpectedDirectory -or
        $entries[0].Uninstall -ine $exact -or -not $entries[0].Quiet.StartsWith($exact+' ',[StringComparison]::OrdinalIgnoreCase)){
        throw "Expected one Apps entry and exact uninstall target: $($entries|ConvertTo-Json -Compress)"
    }
    Write-Host "One Apps entry, unchanged AppId, exact uninstall target: $ExpectedUninstaller"
}
function Find-TaskbarButton {
    $hwnd=[BdInstallerWindowProof]::FindWindow('Shell_TrayWnd',$null)
    if($hwnd -eq [IntPtr]::Zero){return}
    $bar=[System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
    $type=[System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ControlTypeProperty,[System.Windows.Automation.ControlType]::Button)
    $buttons=@($bar.FindAll([System.Windows.Automation.TreeScope]::Descendants,$type) | Where-Object {-not $_.Current.IsOffscreen -and $_.Current.IsEnabled -and $_.Current.Name -match '^BD Explorer(?:$|\s*[-]|\s*,|\s+\d+\s+running)'})
    if($buttons.Count -eq 1){[pscustomobject]@{Handle=$hwnd;Element=$buttons[0];ExplorerPid=$bar.Current.ProcessId}}
}
function Click-TaskbarButton($Button,[bool]$Right) {
    $point=$Button.Element.GetClickablePoint()
    [BdInstallerWindowProof]::ClickTaskbar($Button.Handle,[int]$point.X,[int]$point.Y,$Right)
}
function Attempt-ActualTaskbarPin {
    # Optional optical/UIA route, only on the disposable English runner. Do
    # not create an undocumented Taskband value or treat a synthetic link as
    # proof of a real Taskbar pin. Require a unique GUI button and generated file.
    $clicked=$false
    try {
        $before=@(Get-ChildItem -LiteralPath $pinDir -Filter '*.lnk' -File | ForEach-Object {$_.FullName})
        $button=Wait-Value { Find-TaskbarButton } 'real old Taskbar product button' 8
        if(-not (Click-TaskbarButton $button $true)){throw 'Taskbar button is not safely clickable.'}
        $clicked=$true
        $menu=Wait-Value {
            $items=@()
            foreach($window in [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children,[System.Windows.Automation.Condition]::TrueCondition)){
                if($window.Current.ProcessId -ne $button.ExplorerPid -or $window.Current.IsOffscreen){continue}
                $name=[System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::NameProperty,'Pin to taskbar')
                foreach($item in $window.FindAll([System.Windows.Automation.TreeScope]::Descendants,$name)){
                    if($item.Current.IsEnabled -and -not $item.Current.IsOffscreen -and $item.Current.ControlType -in @([System.Windows.Automation.ControlType]::MenuItem,[System.Windows.Automation.ControlType]::Button)){$items+=@($item)}
                }
            }
            if($items.Count -eq 1){$items[0]}
        } 'actual Pin to taskbar menu action' 5
        $menu.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
        $actual=Wait-Value {
            $matches=@(Get-ChildItem -LiteralPath $pinDir -Filter '*.lnk' -File | Where-Object {$_.FullName -notin $before -and $wsh.CreateShortcut($_.FullName).TargetPath -ieq $previousExe})
            if($matches.Count -eq 1){$matches[0].FullName}
        } 'Taskbar-created legacy shortcut' 8
        $taskbarProof.Pin='created-by-actual-taskbar-ui'
        return $actual
    } catch {
        $taskbarProof.Pin='not-verified: '+$_.Exception.Message
        Write-Host "Optional Taskbar UI pin proof unavailable: $($taskbarProof.Pin)"
    } finally {if($clicked){[BdInstallerWindowProof]::Escape()}}
}
# SCM Running precedes asynchronous first-volume indexing and its atomic
# DPAPI-sealed HMAC key creation. Only snapshot a real persisted cache after
# the old app exists; never create a synthetic key or seed index bytes.
function Read-ActualPersistedCache {
    if(-not (Test-Path -LiteralPath $hmac -PathType Leaf)){return}
    $key=Get-Item -LiteralPath $hmac -Force
    if($key.Length -le 0 -or ($key.Attributes -band [IO.FileAttributes]::ReparsePoint)){return}
    $indices=@(Get-ChildItem -LiteralPath $cache -Filter 'index_*.bin' -File -Force |
        Where-Object {$_.Name -match '^index_[A-Za-z]\.bin$' -and $_.Length -gt 0 -and
            -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)})
    if(-not $indices.Count){return}
    [pscustomobject]@{KeySha=(Get-FileHash -LiteralPath $hmac).Hash;KeyLength=$key.Length;KeyAcl=(Get-Acl -LiteralPath $hmac).Sddl;
        IndexFiles=@($indices|Select-Object Name,Length)}
}
function Assert-PersistedCache($Before,$After) {
    if(-not $After -or $Before.KeySha -ne $After.KeySha -or $Before.KeyAcl -cne $After.KeyAcl -or $Before.KeyLength -ne $After.KeyLength){
        throw 'Actual persisted index authentication key or ACL was not preserved.'
    }
    $retained=@($Before.IndexFiles | Where-Object {$_.Name -in @($After.IndexFiles.Name)})
    if(-not $retained.Count){throw 'No actual previously persisted index file remained.'}
}
function Read-PinWitness([string]$Path) {
    if(-not (Test-Path -LiteralPath $Path -PathType Leaf)){throw "Missing exact proof shortcut: $Path"}
    $p=$wsh.CreateShortcut($Path)
    [pscustomobject]@{Path=$Path;Target=$p.TargetPath;WorkingDirectory=$p.WorkingDirectory;Arguments=$p.Arguments;
        Description=$p.Description;Icon=$p.IconLocation;Sha=(Get-FileHash -LiteralPath $Path).Hash;Owner=(Get-Acl -LiteralPath $Path).Owner}
}
function Test-PinIcon([string]$Icon,[string]$ExpectedPath,[int]$ExpectedIndex) {
    # COM may insert a space after the comma. Compare the actual image path and
    # numeric index, not presentation whitespace; the full original is recorded.
    $split=$Icon.LastIndexOf(',')
    if($split -lt 0){return $false}
    $index=0
    $parsed=[int]::TryParse($Icon.Substring($split+1).Trim(),[ref]$index)
    return ($parsed -and $index -eq $ExpectedIndex -and $Icon.Substring(0,$split) -ieq $ExpectedPath)
}
function Find-ExactNewProcess {
    $matches=@(Get-Process -Name BDExplorer -ErrorAction SilentlyContinue | Where-Object {$_.Path -ieq $exe -and -not $_.HasExited})
    if($matches.Count -eq 1){$matches[0]}
}
function Close-ProofApp([Diagnostics.Process]$Process) {
    $guard=Join-Path $install 'search_service_guard.ps1'
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $guard -Phase CloseResident -InstallDirectory $install -ExpectedServiceSha256 (Get-FileHash -LiteralPath $serviceExe).Hash -ExpectedAppSha256 (Get-FileHash -LiteralPath $exe).Hash
    if($LASTEXITCODE -ne 0 -or -not $Process.WaitForExit(5000)){throw 'Could not close the newly installed app for test cleanup.'}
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
# Read-only Restart Manager witness for an unrelated CI file scanner. Never
# invoke RmShutdown/RmRestart, and never select the automatic-close radio.
Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
using System.ComponentModel;
public static class BdInstallerRmProof {
    [StructLayout(LayoutKind.Sequential)] public struct Ft {public uint Low,High;}
    [StructLayout(LayoutKind.Sequential)] public struct Unique {public uint Pid;public Ft Created;}
    [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)] public struct ProcessInfo {
        public Unique Process;
        [MarshalAs(UnmanagedType.ByValTStr,SizeConst=256)] public string Name;
        [MarshalAs(UnmanagedType.ByValTStr,SizeConst=64)] public string Service;
        public int ApplicationType;
        public uint Status,Session;
        [MarshalAs(UnmanagedType.Bool)] public bool Restartable;
    }
    public sealed class Witness {
        public string File,Name,Service;
        public uint Pid,Session;
        public DateTime CreatedUtc;
    }
    [DllImport("rstrtmgr.dll",CharSet=CharSet.Unicode)] static extern int RmStartSession(out uint session,uint flags,StringBuilder key);
    [DllImport("rstrtmgr.dll",CharSet=CharSet.Unicode)] static extern int RmRegisterResources(uint session,uint count,
        [MarshalAs(UnmanagedType.LPArray,ArraySubType=UnmanagedType.LPWStr)] string[] files,uint applications,IntPtr app,uint services,IntPtr names);
    [DllImport("rstrtmgr.dll")] static extern int RmGetList(uint session,out uint needed,ref uint count,[In,Out] ProcessInfo[] info,out uint reason);
    [DllImport("rstrtmgr.dll")] static extern int RmEndSession(uint session);
    public static Witness[] Read(string file) {
        uint session,need=0,count=0,reason=0;
        int code=RmStartSession(out session,0,new StringBuilder(33));
        if(code!=0)throw new Win32Exception(code);
        try {
            code=RmRegisterResources(session,1,new string[]{file},0,IntPtr.Zero,0,IntPtr.Zero);
            if(code!=0)throw new Win32Exception(code);
            ProcessInfo[] data=null;
            for(int n=0;n<4;n++){
                count=data==null?0u:(uint)data.Length;
                code=RmGetList(session,out need,ref count,data,out reason);
                if(code==234){
                    if(need==0||need>2048)throw new InvalidOperationException("Unbounded Restart Manager result");
                    data=new ProcessInfo[need];continue;
                }
                if(code!=0)throw new Win32Exception(code);
                if(reason!=0)throw new InvalidOperationException("Restart Manager reports required reboot: "+reason);
                if(count>0&&(data==null||count>data.Length))throw new InvalidOperationException("Invalid Restart Manager count");
                var results=new Witness[count];
                for(int i=0;i<count;i++){
                    var p=data[i];
                    long ticks=((long)p.Process.Created.High<<32)|p.Process.Created.Low;
                    results[i]=new Witness{File=file,Name=p.Name,Service=p.Service,Pid=p.Process.Pid,
                        Session=p.Session,CreatedUtc=DateTime.FromFileTimeUtc(ticks)};
                }
                return results;
            }
            throw new InvalidOperationException("Restart Manager inventory changed repeatedly.");
        } finally {RmEndSession(session);}
    }
}
'@
function Wait-ExactUpgradeFilesUnlocked([int]$Seconds=45) {
    # Inno logs exactly three registered files. Search service image is
    # excluded by installer CloseApplicationsFilterExcludes; it is stopped
    # by the independently verified service guard at its normal stage.
    $paths=@($previousExe,(Join-Path $previousInstall 'pdfium.dll'),$previousArgusExe)
    if($paths.Count -ne 3){throw 'Expected three exact old package paths.'}
    foreach($p in $paths){
        $item=Get-Item -LiteralPath $p -Force
        if($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw "Unsafe proof path $p"}
    }
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $last=''
    do {
        $locks=@(foreach($p in $paths){[BdInstallerRmProof]::Read($p)})
        $witness=@(foreach($l in $locks){
            $proc=Get-CimInstance Win32_Process -Filter ("ProcessId="+$l.Pid) -ErrorAction SilentlyContinue
            $owner='unverified or ended';$image=''
            if($proc -and $proc.CreationDate -and [Math]::Abs(($proc.CreationDate.ToUniversalTime()-$l.CreatedUtc).TotalSeconds) -lt 1){
                $image=$proc.ExecutablePath
                try{$result=Invoke-CimMethod -InputObject $proc -MethodName GetOwnerSid;if($result.ReturnValue -eq 0){$owner=$result.Sid}}catch{}
            }
            [pscustomobject]@{LockedFile=$l.File;Pid=$l.Pid;CreatedUtc=$l.CreatedUtc;DisplayName=$l.Name;Session=$l.Session;Image=$image;Owner=$owner}
        })
        $blocked=@()
        if(-not $locks.Count){
            foreach($p in $paths){
                $h=$null
                try{$h=[IO.File]::Open($p,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)}
                catch [IO.IOException] {$blocked+=@($p)}
                finally{if($h){$h.Dispose()}}
            }
            if(-not $blocked.Count){
                Write-Host 'Restart Manager exact three package files have no holders and non-writing exclusive handles succeeded.'
                return
            }
        }
        $state=[ordered]@{Locks=$witness;ExclusiveOpenBlocked=$blocked}|ConvertTo-Json -Depth 5 -Compress
        if($state -cne $last){Write-Host ("Read-only Restart Manager lock evidence: "+$state);$last=$state}
        if($Seconds -le 0){break}
        Start-Sleep -Milliseconds 1500
    }while($watch.Elapsed.TotalSeconds -lt $Seconds)
    throw 'Unrelated file lock did not clear within bounded wait; did not close applications or proceed.'
}
function Resolve-VerifiedRestartManagerPage($Window,[bool]$AlreadyResolved) {
    $radioCond=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::RadioButton)
    $radios=@($Window.FindAll([Windows.Automation.TreeScope]::Descendants,$radioCond))
    $dont=@($radios|Where-Object {($_.Current.Name -replace '&','') -eq 'Do not close the applications' -and $_.Current.IsEnabled -and -not $_.Current.IsOffscreen})
    $auto=@($radios|Where-Object {($_.Current.Name -replace '&','') -eq 'Automatically close the applications' -and $_.Current.IsEnabled -and -not $_.Current.IsOffscreen})
    if($dont.Count -eq 0 -and $auto.Count -eq 0){return $false}
    if($AlreadyResolved){return $false} # Never repeat the action; wait for the wizard to advance.
    if($dont.Count -ne 1 -or $auto.Count -ne 1){throw 'Ambiguous Restart Manager prompt; refusing automatic closure.'}
    $pidExpected=$Window.Current.ProcessId
    if($dont[0].Current.ProcessId -ne $pidExpected -or $auto[0].Current.ProcessId -ne $pidExpected){throw 'Restart Manager radio controls do not belong to exact wizard.'}
    foreach($process in $old+$owned){if(-not $process.HasExited){throw 'A verified owned app/Argus is still alive at the unrelated-lock prompt.'}}
    if($control.HasExited -or $other.HasExited -or $otherNewName.HasExited){throw 'Unrelated proof process unexpectedly exited.'}
    Wait-ExactUpgradeFilesUnlocked
    $select=$dont[0].GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern)
    $automatic=$auto[0].GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern)
    $select.Select()
    if(-not $select.Current.IsSelected -or $automatic.Current.IsSelected){throw 'Cannot verify Do not close selection.'}
    $buttons=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::Button)
    $next=@($Window.FindAll([Windows.Automation.TreeScope]::Descendants,$buttons)|Where-Object {
        ($_.Current.Name -replace '&','') -match '^Next\s*>?$' -and $_.Current.IsEnabled -and -not $_.Current.IsOffscreen -and $_.Current.ProcessId -eq $pidExpected})
    if($next.Count -ne 1){throw 'Cannot identify exact safe Restart Manager Next button.'}
    # Reconfirm zero locks immediately before moving forward, no force or reboot.
    Wait-ExactUpgradeFilesUnlocked 0
    if(-not $select.Current.IsSelected -or $automatic.Current.IsSelected){throw 'Restart Manager safe radio selection changed.'}
    $next[0].GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    Write-Host 'Interactive Restart Manager: actual Do not close radio verified, exact files clear, Next invoked; no process closed.'
    return $true
}
function Invoke-WizardUpgrade([string]$Path) {
    $log=Join-Path $proof 'interactive-upgrade.log'
    $setup=Start-Process -FilePath (Resolve-Path -LiteralPath $Path).Path -ArgumentList @('/LANG=english','/SP-','/NORESTART',('/LOG="{0}"' -f $log)) -PassThru
    $pressedInstall=$false
    $finished=$false
    $restartManagerResolved=$false
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $diagnosticAt=0
    try {
        while(-not $setup.HasExited -and $clock.Elapsed.TotalSeconds -lt 155) {
            # Follow only the exact held Setup root and its observed descendants.
            # Inno may launch a temporary wizard process more than one level down.
            $family=@([int]$setup.Id)
            for($depth=0;$depth -lt 4;$depth++){
                $next=@($family | ForEach-Object {Get-CimInstance Win32_Process -Filter "ParentProcessId=$_" | ForEach-Object {[int]$_.ProcessId}} | Where-Object {$_ -notin $family} | Select-Object -Unique)
                if($next.Count -eq 0){break}
                $family+=@($next)
            }
            $diagnose=($clock.Elapsed.TotalSeconds -ge $diagnosticAt)
            if($diagnose){$diagnosticAt=$clock.Elapsed.TotalSeconds+12;Write-Host "Actual Setup root $($setup.Id) family: $($family -join ',')"}

            $desktop=[System.Windows.Automation.AutomationElement]::RootElement
            foreach($window in $desktop.FindAll([System.Windows.Automation.TreeScope]::Children,[System.Windows.Automation.Condition]::TrueCondition)) {
                try {
                    $win=$window.Current
                    if($diagnose -and ($win.ProcessId -in $family -or $win.ClassName -eq 'TWizardForm')){
                        Write-Host ("Setup UIA candidate: PID={0} HWND={1} Class={2} Name={3} Offscreen={4}" -f $win.ProcessId,$win.NativeWindowHandle,$win.ClassName,$win.Name,$win.IsOffscreen)
                    }
                    if($win.ProcessId -notin $family -or $win.ClassName -ne 'TWizardForm' -or $win.NativeWindowHandle -eq 0 -or
                        [BdInstallerWindowProof]::Pid([IntPtr]$win.NativeWindowHandle) -ne $win.ProcessId){continue}
                    if($pressedInstall -and -not $finished -and (Resolve-VerifiedRestartManagerPage $window $restartManagerResolved)){
                        $restartManagerResolved=$true
                        continue
                    }
                    $buttonCondition=[System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ControlTypeProperty,[System.Windows.Automation.ControlType]::Button)
                    $invoked=$false
                    foreach($button in $window.FindAll([System.Windows.Automation.TreeScope]::Descendants,$buttonCondition)) {
                        $name=$button.Current.Name -replace '&',''
                        if($diagnose){Write-Host ("Setup related button: Name={0} Enabled={1} Offscreen={2}" -f $name,$button.Current.IsEnabled,$button.Current.IsOffscreen)}
                        if(-not $button.Current.IsEnabled -or $button.Current.IsOffscreen){continue}
                        if((-not $pressedInstall -and $name -match '^(Next\s*>?|Install)$') -or ($pressedInstall -and $name -eq 'Finish')) {
                            $invoker=$button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
                            $invoker.Invoke()
                            $invoked=$true
                            Write-Host "Interactive wizard: $name"
                            if($name -eq 'Install'){$pressedInstall=$true}
                            if($name -eq 'Finish'){$finished=$true}
                            break
                        }
                    }
                    if(-not $invoked){
                        $native=[BdInstallerWindowProof]::ClickNativeWizardAction([IntPtr]$win.NativeWindowHandle,[uint32]$win.ProcessId,$pressedInstall)
                        if($native){
                            Write-Host "Interactive wizard actual native button: $native"
                            if($native -eq 'Install'){$pressedInstall=$true}
                            if($native -eq 'Finish'){$finished=$true}
                        }
                    }
                } catch [System.Windows.Automation.ElementNotAvailableException] {}
            }
            Start-Sleep -Milliseconds 350
        }
        if(-not $setup.HasExited){
            # This is a clean synthetic desktop; capture actual failed wizard
            # state before closing only our held Setup root.
            Add-Type -AssemblyName System.Drawing,System.Windows.Forms
            $bounds=[Windows.Forms.SystemInformation]::VirtualScreen
            $bmp=[Drawing.Bitmap]::new($bounds.Width,$bounds.Height)
            $g=[Drawing.Graphics]::FromImage($bmp)
            try{$g.CopyFromScreen($bounds.Location,[Drawing.Point]::Empty,$bounds.Size);$bmp.Save((Join-Path $proof 'setup-wizard-timeout.png'))}
            finally{$g.Dispose();$bmp.Dispose()}
            throw 'Interactive upgrade did not finish without manual app closure.'
        }
        if(-not $pressedInstall -or -not $finished -or $setup.ExitCode -ne 0){throw "Interactive wizard failed: Install=$pressedInstall Finish=$finished exit=$($setup.ExitCode)"}
        if(-not (Select-String -LiteralPath $log -SimpleMatch 'BD Explorer resident shutdown:' -Quiet)){throw 'No targeted resident shutdown evidence in Setup log.'}
        if(Select-String -LiteralPath $log -SimpleMatch 'forced verified unresponsive PID' -Quiet){throw 'Responsive resident upgrade unexpectedly forced an app.'}
        if(-not (Select-String -LiteralPath $log -SimpleMatch 'Need to restart Windows? No' -Quiet)){throw 'Installer did not prove no restart.'}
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
$otherNewName=$null
$pin=$null
$unrelatedPin=$null
$new=$null
$uiPin=$null
$uiProcess=$null
$taskbarProof=[ordered]@{Pin='not-attempted';Click='not-attempted';Repointed=$false;ExactNewProcess=$false}
try {
    Quiet-Setup $PreviousInstaller 'install-previous'
    if((Get-FileHash -LiteralPath $previousExe).Hash -ne $PreviousAppSha){throw 'Previous app identity mismatch.'}
    if((Get-FileHash -LiteralPath (Join-Path $ReleaseDirectory 'mtt-file-manager.exe')).Hash -eq $PreviousAppSha){throw 'Expected a distinct exact old application for the upgrade proof.'}
    $previousReg=Get-ItemProperty -LiteralPath $entry
    if(([string]$previousReg.InstallLocation).TrimEnd('\') -ine $previousInstall){throw 'Legacy AppId registration path mismatch.'}
    $oldUninstaller=@(Get-ChildItem -LiteralPath $previousInstall -Filter 'unins*.exe' -File)
    if($oldUninstaller.Count -ne 1){throw 'Expected one previous uninstaller.'}
    Assert-OneAppsEntry $previousInstall $oldUninstaller[0].FullName
    $oldService=Get-CimInstance Win32_Service -Filter "Name='MTTFileManagerSearch'"
    if($oldService.PathName -ine ('"'+$previousServiceExe+'"') -or $oldService.State -ne 'Running'){throw 'Legacy service not running at its exact previous path.'}
    $oldDacl=(& sc.exe sdshow MTTFileManagerSearch | Where-Object {$_.Trim() -match '^[OGDS]:'} | ForEach-Object {$_.Trim()}) -join ''
    if(!$oldDacl){throw 'Could not obtain old service permissions.'}
    $scheduler=New-Object -ComObject 'Schedule.Service'
    $scheduler.Connect();$taskFolder=$scheduler.GetFolder('\')
    $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $taskName='BDExplorer-Resident-'+$sid
    $oldTask=$taskFolder.GetTask($taskName)
    $oldAction=$oldTask.Definition.Actions.Item(1)
    if($oldAction.Path -ine $previousExe -or $oldAction.WorkingDirectory -ine $previousInstall -or
        $oldAction.Arguments -cne '--resident-startup'){throw 'Legacy resident task did not have exact original path.'}
    $oldTaskAcl=$oldTask.GetSecurityDescriptor(5)
    Assert-Prefs $true
    $controlDir=(New-Item -ItemType Directory -Path (Join-Path $proof 'Standalone')).FullName
    Copy-Item -LiteralPath $previousArgusExe -Destination $controlDir
    $control=Start-Process -FilePath (Join-Path $controlDir 'Argus.exe') -ArgumentList @('--identifier',('dev.argus.installerprobe.'+[Guid]::NewGuid().ToString('N')),'--opaque-window','--hidden') -WorkingDirectory $controlDir -PassThru
    $unrelatedPath=Join-Path $controlDir 'mtt-file-manager.exe'
    Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\ping.exe') -Destination $unrelatedPath
    $other=Start-Process -FilePath $unrelatedPath -ArgumentList @('-t','127.0.0.1') -WindowStyle Hidden -PassThru
    $unrelatedNewPath=Join-Path $controlDir 'BDExplorer.exe'
    Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\ping.exe') -Destination $unrelatedNewPath
    $otherNewName=Start-Process -FilePath $unrelatedNewPath -ArgumentList @('-t','127.0.0.1') -WindowStyle Hidden -PassThru
    # A real .lnk in the actual current user's pinned-taskbar directory. This
    # verifies shortcut repoint/launch without claiming a Taskband UI pin.
    $pinDir=Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'
    $null=New-Item -ItemType Directory -Path $pinDir -Force
    $pin=Join-Path $pinDir ('BDMigration-'+[Guid]::NewGuid().ToString('N')+'.lnk')
    $unrelatedPin=Join-Path $pinDir ('UnrelatedBDMigration-'+[Guid]::NewGuid().ToString('N')+'.lnk')
    $wsh=New-Object -ComObject WScript.Shell
    $link=$wsh.CreateShortcut($pin)
    $link.TargetPath=$previousExe;$link.WorkingDirectory=$previousInstall
    $link.Arguments=('--open-folder "{0}"' -f $folder);$link.Description='Legacy BD Explorer link migration proof'
    $link.IconLocation=$previousExe+',0';$link.Save()
    $pinArgs=$link.Arguments;$pinDescription=$link.Description
    $link=$wsh.CreateShortcut($unrelatedPin)
    $link.TargetPath=$unrelatedPath;$link.Arguments='-n 1 127.0.0.1';$link.Save()
    $unrelatedPinSha=(Get-FileHash -LiteralPath $unrelatedPin).Hash
    $oldPinReadback=Read-PinWitness $pin
    $oldUnrelatedReadback=Read-PinWitness $unrelatedPin
    if($oldPinReadback.Target -ine $previousExe -or $oldPinReadback.WorkingDirectory -ine $previousInstall -or
        $oldPinReadback.Arguments -cne $pinArgs -or $oldPinReadback.Description -cne $pinDescription -or
        -not (Test-PinIcon $oldPinReadback.Icon $previousExe 0)){throw ('Invalid old pin fixture: '+($oldPinReadback|ConvertTo-Json -Compress))}
    [ordered]@{Fixture=$Fixture;UserSid=$sid;PinDirectory=$pinDir;RoamingAppData=[Environment]::GetFolderPath('ApplicationData');
        Old=$oldPinReadback;Unrelated=$oldUnrelatedReadback}|ConvertTo-Json -Depth 4|Set-Content (Join-Path $proof 'pin-before.json') -Encoding UTF8
    $argsOld=if($Fixture -eq 'visible-argus'){@('--task-manager')}else{@('--open-folder',('"{0}"' -f $folder))}
    $old+=Start-Process -FilePath $previousExe -ArgumentList $argsOld -WorkingDirectory $previousInstall -PassThru
    if($Fixture -eq 'multiple'){
        $null=Wait-Value { Find-Window $old[0] $true } 'first installed window' 55
        # Shell folder requests always hand off; a normal no-argument launch honors the multi-instance option.
        $old+=Start-Process -FilePath $previousExe -WorkingDirectory $previousInstall -PassThru
    }
    foreach($instance in $old) {
        $hwnd=Wait-Value { Find-Window $instance $true } 'visible installed window' 55
        $argus=Wait-Value { Get-OwnedArgus $instance } 'owned pinned Argus process' 25
        $owned+=@($argus)
        if($Fixture -eq 'visible-argus'){
            $null=Wait-Value { [BdInstallerWindowProof]::EmbeddedVisible($hwnd,[uint32]$argus.Id) } 'real visible Argus child' 20
        }
        if($Fixture -eq 'hidden') {
            if($fromLegacy){$uiPin=Attempt-ActualTaskbarPin}else{$taskbarProof.Pin='not-attempted: already branded same-path upgrade'}
            if(-not [BdInstallerWindowProof]::PostMessage($hwnd,0x10,[IntPtr]::Zero,[IntPtr]::Zero)){throw 'Native X failed.'}
            $null=Wait-Value { Find-Window $instance $false } 'same-PID resident hidden after X' 12
        }
    }
    if($control.HasExited -or $other.HasExited -or $otherNewName.HasExited){throw 'An unrelated-process positive control did not initialize.'}
    foreach($instance in $old+$owned){if($instance.HasExited){throw 'Existing app or owned Argus exited before upgrade.'}}
    $cacheBefore=Wait-Value {Read-ActualPersistedCache} 'actual old service HMAC and at least one nonempty persisted index_*.bin' 120
    $cacheHash=$cacheBefore.KeySha
    Write-Host ("Actual old persisted cache verified: "+($cacheBefore|ConvertTo-Json -Depth 4 -Compress))
    foreach($instance in $old+$owned){if($instance.HasExited){throw 'Existing app or owned Argus exited during actual index persistence wait.'}}
    # Unknown files in the protected old tree must not be recursively deleted.
    # Fixture-only DLL is a signed Windows library copied after the old app
    # starts; no video viewer is invoked; remove it after hash proof and before
    # the new GUI launch. It is not bundled into the new installer.
    $unknown=Join-Path $previousInstall 'UserKept'
    $null=New-Item -ItemType Directory -Path $unknown
    $sentinel=Join-Path $unknown 'keep-user-data.txt'
    [IO.File]::WriteAllText($sentinel,'synthetic user-created file to preserve')
    $oldRuntime=Join-Path $previousInstall 'libmpv-2.dll'
    $newRuntime=Join-Path $install 'libmpv-2.dll'
    Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\version.dll') -Destination $oldRuntime
    foreach($item in @($unknown,$sentinel,$oldRuntime)){
        $acl=Get-Acl -LiteralPath $item
        $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
        Set-Acl -LiteralPath $item -AclObject $acl
    }
    $sentinelSha=(Get-FileHash -LiteralPath $sentinel).Hash;$oldRuntimeSha=(Get-FileHash -LiteralPath $oldRuntime).Hash
    if($fromLegacy -and $Fixture -eq 'hidden'){Seed-LegacyShellIntegration}
    $upgradeMs=Invoke-WizardUpgrade $Installer
    if($fromLegacy -and $Fixture -eq 'hidden'){Assert-ProbeValues Upgraded}
    foreach($instance in $old+$owned){if(-not $instance.WaitForExit(5000)){throw "Existing owned process survived upgrade: $($instance.Id)"}}
    if($control.HasExited -or $other.HasExited -or $otherNewName.HasExited){throw 'Upgrade closed an unrelated process.'}
    foreach($pair in @(@('BDExplorer.exe','mtt-file-manager.exe'),@('BDExplorerSearchService.exe','mtt-search-service.exe'),@('pdfium.dll','pdfium.dll'))){
        if((Get-FileHash -LiteralPath (Join-Path $install $pair[0])).Hash -ne
            (Get-FileHash -LiteralPath (Join-Path $ReleaseDirectory $pair[1])).Hash){throw "New installed bytes mismatch: $($pair[0])"}
    }
    $uninstall=@(Get-ChildItem -LiteralPath $install -Filter 'unins*.exe' -File)
    if($uninstall.Count -ne 1){throw 'Expected one new uninstaller.'}
    Assert-OneAppsEntry $install $uninstall[0].FullName
    $newReg=Get-ItemProperty -LiteralPath $entry
    if($newReg.InstallLocation.TrimEnd('\') -ine $install -or $newReg.Publisher -ne 'BD Explorer' -or
        ([string]$newReg.DisplayIcon).TrimStart('"') -notlike ($exe+'*')){throw 'New AppId registration/path/branding mismatch.'}
    if($fromLegacy -and ((Test-Path -LiteralPath $previousExe) -or (Test-Path -LiteralPath $previousServiceExe) -or
        (Test-Path -LiteralPath $oldUninstaller[0].FullName) -or (Test-Path -LiteralPath $oldRuntime))){
        throw 'Legacy installed executable or uninstaller remained.'
    }
    if((Test-Path -LiteralPath (Join-Path $install 'mtt-file-manager.exe')) -or
        (Test-Path -LiteralPath (Join-Path $install 'mtt-search-service.exe')) -or
        (-not $fromLegacy -and (Test-Path -LiteralPath $legacyInstall))){throw 'Upgrade exposed an unexpected legacy layout.'}
    if((Get-FileHash -LiteralPath $sentinel).Hash -ne $sentinelSha -or
        (Get-FileHash -LiteralPath $newRuntime).Hash -ne $oldRuntimeSha){throw 'Unknown old data or optional runtime bytes not preserved.'}
    Remove-Item -LiteralPath $newRuntime -Force # synthetic test DLL only
    $newService=Get-CimInstance Win32_Service -Filter "Name='MTTFileManagerSearch'"
    $newDacl=(& sc.exe sdshow MTTFileManagerSearch | Where-Object {$_.Trim() -match '^[OGDS]:'} | ForEach-Object {$_.Trim()}) -join ''
    if($newService.State -ne 'Running' -or $newService.PathName -ine ('"'+$serviceExe+'"') -or
        $newDacl -cne $oldDacl -or $newService.StartName -ne $oldService.StartName -or
        $newService.StartMode -ne $oldService.StartMode -or (Get-FileHash -LiteralPath $hmac).Hash -ne $cacheHash){
        throw 'Search service identity/ACL/cache was not preserved across path migration.'
    }
    $cacheAfter=Wait-Value {Read-ActualPersistedCache} 'actual retained persisted index after upgrade' 30
    Assert-PersistedCache $cacheBefore $cacheAfter
    Write-Host ("Actual retained index after upgrade: "+($cacheAfter|ConvertTo-Json -Depth 4 -Compress))
    $newTask=$taskFolder.GetTask($taskName)
    $newAction=$newTask.Definition.Actions.Item(1)
    if($newAction.Path -ine $exe -or $newAction.WorkingDirectory -ine $install -or
        $newAction.Arguments -cne '--resident-startup' -or $newTask.GetSecurityDescriptor(5) -cne $oldTaskAcl -or
        $newTask.Enabled -ne ($Fixture -ne 'multiple')){throw 'Owned resident task action, ACL, or persisted ON/OFF was not migrated.'}
    $newLink=$wsh.CreateShortcut($pin)
    $pinReadback=Read-PinWitness $pin
    $unrelatedReadback=Read-PinWitness $unrelatedPin
    $pinChecks=[ordered]@{Target=($newLink.TargetPath -ieq $exe);WorkingDirectory=($newLink.WorkingDirectory -ieq $install);
        Arguments=($newLink.Arguments -ceq $pinArgs);Description=($newLink.Description -ceq $pinDescription);
        Icon=(Test-PinIcon $newLink.IconLocation $exe 0);Owner=($oldPinReadback.Owner -eq $pinReadback.Owner);
        ExistingBrandedPinBytesUnchanged=($fromLegacy -or $oldPinReadback.Sha -eq $pinReadback.Sha);UnrelatedHash=($unrelatedReadback.Sha -eq $unrelatedPinSha)}
    $pinEvidence=[ordered]@{Fixture=$Fixture;PreviousLayout=$PreviousLayout;UserSid=$sid;PinDirectory=$pinDir;Old=$oldPinReadback;New=$pinReadback;
        UnrelatedOld=$oldUnrelatedReadback;UnrelatedNew=$unrelatedReadback;ExpectedTarget=$exe;ExpectedWorkingDirectory=$install;
        ExpectedArgs=$pinArgs;ExpectedDescription=$pinDescription;ExpectedIconPath=$exe;ExpectedIconIndex=0;Checks=$pinChecks}
    $pinEvidence|ConvertTo-Json -Depth 5|Set-Content (Join-Path $proof 'pin-metadata-proof.json') -Encoding UTF8
    Write-Host ('Actual shortcut fields '+($pinEvidence|ConvertTo-Json -Depth 5 -Compress))
    if(@($pinChecks.Values|Where-Object {-not $_}).Count -ne 0){
        throw ('Real legacy pinned-directory shortcut metadata or unrelated shortcut changed incorrectly: '+($pinChecks|ConvertTo-Json -Compress))
    }
    $startMenu=Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'BD Explorer\BD Explorer.lnk'
    if($wsh.CreateShortcut($startMenu).TargetPath -ine $exe){throw 'Start menu shortcut does not point to the renamed app.'}
    Assert-Prefs $false
    if($uiPin){
        if(-not (Test-Path -LiteralPath $uiPin) -or $wsh.CreateShortcut($uiPin).TargetPath -ine $exe){throw 'The Taskbar-created old pin did not migrate to the exact new app.'}
        $taskbarProof.Repointed=$true
        if(Find-ExactNewProcess){throw 'Unexpected new app already running before Taskbar click.'}
        try {
            $button=Wait-Value { Find-TaskbarButton } 'actual pinned Taskbar product button' 10
            if(-not (Click-TaskbarButton $button $false)){throw 'Actual pinned button is not safely clickable.'}
            $taskbarProof.Click='actual-left-click'
            $uiProcess=Wait-Value { Find-ExactNewProcess } 'exact app process from actual Taskbar click' 20
            $null=Wait-Value { Find-Window $uiProcess $true } 'visible root from actual Taskbar click' 30
            $taskbarProof.ExactNewProcess=$true
            $taskbarProof.Click='verified-new-window-and-executable'
        } catch {
            $taskbarProof.Click='not-verified: '+$_.Exception.Message
            Write-Host "Optional actual Taskbar click did not prove a new window: $($taskbarProof.Click)"
        }
        # No process from the optional pin exercise may masquerade as the
        # subsequent independent synthetic shortcut launch proof.
        $uiProcess=Find-ExactNewProcess
        if($uiProcess){Close-ProofApp $uiProcess}
    }
    # Shell launches the actual repointed .lnk and its preserved folder args.
    if(Find-ExactNewProcess){throw 'Unexpected new app running before shortcut launch.'}
    Start-Process -FilePath $pin
    $new=Wait-Value { Find-ExactNewProcess } 'actual shortcut app process' 20
    if($new.Path -ine $exe){throw 'Repointed shortcut launched the wrong executable.'}
    $null=Wait-Value { Find-Window $new $true } 'upgraded installed window' 55
    $null=Wait-Value { Get-OwnedArgus $new } 'upgraded pinned Argus' 25
    Close-ProofApp $new
    if($fromLegacy -and $Fixture -eq 'hidden'){Assert-ProbeValues Upgraded}
    Quiet-Setup $uninstall[0].FullName 'uninstall'
    Assert-OneAppsEntry '' '' $true
    if($fromLegacy -and $Fixture -eq 'hidden'){Assert-ProbeValues Restored}
    if((Get-Service MTTFileManagerSearch -ErrorAction SilentlyContinue) -or (Test-Path -LiteralPath $exe) -or (Test-Path -LiteralPath $entry)){
        throw 'Uninstall left app or search service.'
    }
    Assert-Prefs $false
    if($control.HasExited -or $other.HasExited -or $otherNewName.HasExited){throw 'An unrelated process did not survive installer lifecycle.'}
    if((Get-FileHash -LiteralPath $sentinel).Hash -ne $sentinelSha -or (Get-FileHash -LiteralPath $hmac).Hash -ne $cacheHash){throw 'Unexpected old sentinel/cache change during uninstall.'}
    $cacheAfterUninstall=Read-ActualPersistedCache
    Assert-PersistedCache $cacheBefore $cacheAfterUninstall
    [ordered]@{Fixture=$Fixture;PreviousLayout=$PreviousLayout;WizardMs=$upgradeMs;PersistedCacheBefore=$cacheBefore;PersistedCacheAfter=$cacheAfter;PersistedCacheAfterUninstall=$cacheAfterUninstall;ExistingAppPids=@($old.Id);OwnedArgusPids=@($owned.Id);
        OldAppSha=$PreviousAppSha;NewAppSha=(Get-FileHash -LiteralPath (Join-Path $ReleaseDirectory 'mtt-file-manager.exe')).Hash;
        StandaloneArgusSurvived=$true;UnrelatedBothBasenamesSurvived=$true;PreferencesAndFavoritePreserved=$true;LegacyExecutablesRemoved=$fromLegacy;BrandedAppReplaced=(-not $fromLegacy);SameAppId=$true;OneAppsEntryAndExactUninstallTarget=$true;ActualShellMigrationAndRestore=($fromLegacy -and $Fixture -eq 'hidden');ShellValuesChecked=$registryProbes.Count;TaskbarUI=$taskbarProof;CacheAndServiceAclPreserved=$true;UnknownSentinelAndOptionalRuntimePreserved=$true;ResidentTaskMigrated=$true;PinnedDirectoryLinkRepointedAndLaunched=$true;UnrelatedLinkPreserved=$true;UninstallPassed=$true} |
        ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $proof 'verified.json') -Encoding UTF8
} finally {
    foreach($p in @($old)+@($owned)+@($new,$uiProcess,$control,$other,$otherNewName)){
        if($p -and -not $p.HasExited){$p.Kill();$null=$p.WaitForExit(5000)}
    }
    foreach($linkPath in @($pin,$unrelatedPin,$uiPin)){
        if($linkPath -and (Test-Path -LiteralPath $linkPath)){Remove-Item -LiteralPath $linkPath -Force}
    }
    try {
        for($i=$registryProbes.Count-1;$i -ge 0;$i--){
            $row=$registryProbes[$i]
            Write-ProbeValue $row.Key $row.Name $row.ActualOriginal
        }
    } finally {$hkcu.Dispose()}
}
