# Disposable Windows CI only. Load just the exact read-only helper, never run
# the service guard itself against machine product keys.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP){throw 'Use only a disposable Windows CI runner.'}
$source=Join-Path (Split-Path -Parent $PSScriptRoot) 'search_service_guard.ps1'
$tokens=$null;$errors=$null
$ast=[System.Management.Automation.Language.Parser]::ParseFile($source,[ref]$tokens,[ref]$errors)
if($errors.Count){throw ($errors|Out-String)}
$functions=@($ast.FindAll({param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-OptionalMachineRegistryValue'},$true))
if($functions.Count -ne 1){throw 'Expected exactly one optional machine registry helper.'}
. ([scriptblock]::Create($functions[0].Extent.Text))
$relative='SOFTWARE\BDExplorer-OptionalValueProof-'+[Guid]::NewGuid().ToString('N')
$absolute='HKLM:\'+$relative
$key=$null;$aclBefore=$null;$deniedApplied=$false
try {
    if($null -ne (Get-OptionalMachineRegistryValue $absolute 'Missing')){throw 'Absent key was not absent.'}
    $created=[Microsoft.Win32.Registry]::LocalMachine.CreateSubKey($relative)
    $created.Dispose()
    $key=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($relative,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree,[Security.AccessControl.RegistryRights]::FullControl)
    if($null -eq $key){throw 'Could not open synthetic proof key with its full control handle.'}
    $key.SetValue('Present','owned marker',[Microsoft.Win32.RegistryValueKind]::String)
    $key.SetValue('Empty','',[Microsoft.Win32.RegistryValueKind]::String)
    $key.SetValue('Disabled',0,[Microsoft.Win32.RegistryValueKind]::DWord)
    $key.SetValue('Expandable','%SystemRoot%',[Microsoft.Win32.RegistryValueKind]::ExpandString)
    if($null -ne (Get-OptionalMachineRegistryValue $absolute 'Missing')){throw 'Absent value on existing key was not absent.'}
    if((Get-OptionalMachineRegistryValue $absolute 'Present') -cne 'owned marker'){throw 'Present marker not preserved.'}
    if($null -eq (Get-OptionalMachineRegistryValue $absolute 'Empty') -or (Get-OptionalMachineRegistryValue $absolute 'Empty') -cne ''){throw 'Empty value conflated with absent.'}
    if($null -eq (Get-OptionalMachineRegistryValue $absolute 'Disabled') -or (Get-OptionalMachineRegistryValue $absolute 'Disabled') -ne 0){throw 'DWORD zero conflated with absent.'}
    if((Get-OptionalMachineRegistryValue $absolute 'Expandable') -cne '%SystemRoot%'){throw 'Expandable registry data changed.'}
    $aclBefore=$key.GetAccessControl()
    $acl=$key.GetAccessControl()
    $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User
    $deny=[Security.AccessControl.RegistryAccessRule]::new($sid,[Security.AccessControl.RegistryRights]::ReadKey,[Security.AccessControl.InheritanceFlags]::None,[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Deny)
    $acl.AddAccessRule($deny)
    $key.SetAccessControl($acl);$deniedApplied=$true
    $blocked=$false
    try { $ignored=Get-OptionalMachineRegistryValue $absolute 'Present' }
    catch { $blocked=$true;Write-Host ('Actual access-denied registry lookup rejected: '+$_.Exception.Message) }
    if(-not $blocked){throw 'Denied key was treated as readable or absent.'}
    Write-Host 'Actual Windows PS5 optional registry values: missing key/value, present/empty/string/DWORD0, expandable value and access denied PASS.'
} finally {
    if($key){try{if($deniedApplied){$key.SetAccessControl($aclBefore)}}finally{$key.Dispose()}}
    [Microsoft.Win32.Registry]::LocalMachine.DeleteSubKeyTree($relative,$false)
}
