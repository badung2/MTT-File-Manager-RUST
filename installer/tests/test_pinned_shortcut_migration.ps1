# Exact guard helper regression; only disposable Windows Actions test data.
param([Parameter(Mandatory=$true)][string]$Guard)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP){throw 'Disposable CI only.'}
$tokens=$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Resolve-Path -LiteralPath $Guard).Path,[ref]$tokens,[ref]$errors)
if(@($errors).Count){throw ('Guard syntax: '+($errors|Out-String))}
$names=@('Initialize-PinnedShortcutHandle','Get-PinLinkFields','Test-PinIconMatch','Assert-PinLinkFields','Read-HeldPinBytes',
    'Get-PinBytesHash','Write-HeldPinBytes','Move-VerifiedPinnedShortcut')
foreach($name in $names){
    $defs=@($ast.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true))
    if($defs.Count -ne 1){throw "Expected exact compiled guard helper $name"}
    . ([scriptblock]::Create($defs[0].Extent.Text))
}
$trustedSids=@('S-1-5-18','S-1-5-32-544','S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$fixture=Join-Path $env:RUNNER_TEMP ('bd-pin-guard-'+[Guid]::NewGuid().ToString('N'))
$oldRoot=Join-Path $fixture 'MTT File Manager'
$legacyRoot=$oldRoot
$expected=Join-Path $fixture 'BD Explorer'
$pinDir=Join-Path $fixture 'TaskBar'
$junction=Join-Path $fixture 'Junction'
foreach($folder in @($fixture,$oldRoot,$expected,$pinDir)){$null=New-Item -ItemType Directory -Path $folder}
$legacyApp=Join-Path $oldRoot 'mtt-file-manager.exe'
$app=Join-Path $expected 'BDExplorer.exe'
$unrelatedExe=Join-Path $fixture 'Unrelated.exe'
foreach($file in @($legacyApp,$app,$unrelatedExe)){Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\ping.exe') -Destination $file}
Initialize-PinnedShortcutHandle
$wsh=New-Object -ComObject WScript.Shell
$pin=Join-Path $pinDir 'Legacy pinned.lnk'
$other=Join-Path $pinDir 'Unrelated pinned.lnk'
$hard=Join-Path $pinDir 'Hard link control.lnk'
$custom=Join-Path $pinDir 'Custom icon.lnk'
$lock=$null
function New-ProbeLink($Path,$Target,$Working,$Icon) {
    $s=$wsh.CreateShortcut($Path)
    $s.TargetPath=$Target;$s.WorkingDirectory=$Working;$s.IconLocation=$Icon
    $s.Arguments='-n 1 "127.0.0.1"';$s.Description='Pinned link metadata probe'
    $s.WindowStyle=7;$s.Hotkey='CTRL+ALT+K';$s.Save()
}
function Try-ExpectFailure([scriptblock]$Run,[string]$Match) {
    $caught=$false
    try {$null=& $Run}
    catch {if($_.Exception.ToString() -notmatch $Match){throw};$caught=$true}
    if(-not $caught){throw "Expected fail-closed control: $Match"}
}
try {
    New-ProbeLink $pin $legacyApp $legacyRoot ($legacyApp+',3')
    New-ProbeLink $custom $legacyApp $fixture ($unrelatedExe+',1')
    New-ProbeLink $other $unrelatedExe $fixture ($unrelatedExe+',0')
    $old=Get-PinLinkFields ($wsh.CreateShortcut($pin))
    $customOld=Get-PinLinkFields ($wsh.CreateShortcut($custom))
    $oldHash=(Get-FileHash -LiteralPath $pin).Hash
    $otherHash=(Get-FileHash -LiteralPath $other).Hash
    $owner=(Get-Acl -LiteralPath $pin).GetOwner([Security.Principal.SecurityIdentifier]).Value
    $lock=[BdPinnedShortcutHandle]::Directory($pinDir)
    Try-ExpectFailure {Move-VerifiedPinnedShortcut $pin $sid $wsh $true} 'exact legacy pinned shortcut remains'
    if((Get-FileHash -LiteralPath $pin).Hash -ne $oldHash){throw 'Verify-only modified a pin.'}
    if(Move-VerifiedPinnedShortcut $other $sid $wsh $false){throw 'Unrelated pin was selected.'}
    if(-not (Move-VerifiedPinnedShortcut $pin $sid $wsh $false)){throw 'Exact legacy pin was not selected.'}
    if(-not (Move-VerifiedPinnedShortcut $custom $sid $wsh $false)){throw 'Exact legacy pin with custom icon was not selected.'}
    $want=[pscustomobject]@{Target=$app;Working=$expected;Args=$old.Args;Description=$old.Description;Icon=$app+',3';Hotkey=$old.Hotkey;WindowStyle=$old.WindowStyle}
    Assert-PinLinkFields (Get-PinLinkFields ($wsh.CreateShortcut($pin))) $want
    $customWant=[pscustomobject]@{Target=$app;Working=$customOld.Working;Args=$customOld.Args;Description=$customOld.Description;
        Icon=$customOld.Icon;Hotkey=$customOld.Hotkey;WindowStyle=$customOld.WindowStyle}
    Assert-PinLinkFields (Get-PinLinkFields ($wsh.CreateShortcut($custom))) $customWant
    if((Get-FileHash -LiteralPath $other).Hash -ne $otherHash -or (Get-Acl -LiteralPath $pin).GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $owner){throw 'Unrelated file or exact owner changed.'}
    if(Move-VerifiedPinnedShortcut $pin $sid $wsh $true){throw 'Old target remained.'}
    $null=New-Item -ItemType HardLink -Path $hard -Target $other
    try {Try-ExpectFailure {Move-VerifiedPinnedShortcut $hard $sid $wsh $false} 'Unsafe pinned shortcut object'}
    finally {[IO.File]::Delete($hard)}
    if((Get-FileHash -LiteralPath $other).Hash -ne $otherHash){throw 'Hard-link negative control changed target bytes.'}
    $null=New-Item -ItemType Junction -Path $junction -Target $pinDir
    try {Try-ExpectFailure {[BdPinnedShortcutHandle]::Directory($junction)} 'Unsafe pinned shortcut object'}
    finally {& "$env:SystemRoot\System32\cmd.exe" /d /c ('rmdir "'+$junction+'"');if($LASTEXITCODE){throw 'Synthetic junction cleanup failed.'}}
    if(@(Get-ChildItem -LiteralPath $expected -Force -Filter '.bd-pin-*').Count){throw 'Unexpected migration staging residue.'}
    Write-Host 'Actual PS5 pinned shortcut regression PASS: exact target/working/icon/index and custom icon, args/description/hotkey/window style, owner, unrelated bytes, verify-only, hardlink and reparse rejection.'
} finally {
    if($lock){$lock.Dispose()}
    if(Test-Path -LiteralPath $junction){& "$env:SystemRoot\System32\cmd.exe" /d /c ('rmdir "'+$junction+'"')}
    Remove-Item -LiteralPath $fixture -Recurse -Force
}
