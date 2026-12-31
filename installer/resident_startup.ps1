# Embedded in the elevated executable. Configure only the exact protected
# installed app and the currently logged-on administrator's own account.
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
Set-StrictMode -Version Latest
$mode=$env:BD_EXPLORER_RESIDENT_MODE
$root=[Environment]::GetFolderPath('ProgramFiles')
$install=Join-Path $root 'MTT File Manager'
$exe=Join-Path $install 'mtt-file-manager.exe'
$prefix='BDExplorer-Resident-'
$marker='BD Explorer resident login (E3A9F1B2-7C4D-4E5F-8A1B-2C3D4E5F6A7B)'
$taskArgument='--resident-startup'
$admins='S-1-5-32-544'
$system='S-1-5-18'
$trusted=@($system,$admins,'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
$sid=$identity.User.Value
$principal=[Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Resident login configuration requires the already elevated administrator.'
}
if ($mode -notin @('Enable','Disable','Uninstall') -or $env:BD_EXPLORER_RESIDENT_EXE -ine $exe) {
    throw 'Invalid resident login operation or unprotected executable.'
}
$generation=Get-ItemPropertyValue -LiteralPath 'HKLM:\SOFTWARE\MTT-File-Manager' -Name InstallGeneration
if ([string]::IsNullOrWhiteSpace($generation)) { throw 'Verified installer registration is absent.' }

$replaceRights=[Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor [Security.AccessControl.FileSystemRights]::Delete -bor
    [Security.AccessControl.FileSystemRights]::ChangePermissions -bor [Security.AccessControl.FileSystemRights]::TakeOwnership -bor [Security.AccessControl.FileSystemRights]::WriteAttributes -bor [Security.AccessControl.FileSystemRights]::WriteExtendedAttributes
$writeRights=$replaceRights -bor [Security.AccessControl.FileSystemRights]::WriteData -bor [Security.AccessControl.FileSystemRights]::AppendData
function Assert-ProtectedItem($item,[int]$mask) {
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Reparse point rejected: $($item.FullName)"
    }
    $acl=Get-Acl -LiteralPath $item.FullName
    if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $trusted) {
        throw "Unsafe installation owner: $($item.FullName)"
    }
    foreach ($ace in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
        if ($ace.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
            $ace.IdentityReference.Value -notin $trusted -and ([int]$ace.FileSystemRights -band $mask) -and
            -not ($ace.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly)) {
            throw "Unprivileged installation write/replace permission: $($item.FullName)"
        }
    }
}
if ($mode -eq 'Enable') {
    # Above Program Files reject unprivileged child replacement, not sibling creation.
    $ancestor=Get-Item -LiteralPath $root -Force
    Assert-ProtectedItem $ancestor $writeRights
    while ($null -ne $ancestor.Parent) {
        $ancestor=$ancestor.Parent
        Assert-ProtectedItem $ancestor $replaceRights
    }
    $pending=[Collections.Generic.Stack[IO.FileSystemInfo]]::new()
    $pending.Push((Get-Item -LiteralPath $install -Force))
    while ($pending.Count -gt 0) {
        $item=$pending.Pop()
        Assert-ProtectedItem $item $writeRights
        if ($item.PSIsContainer) {
            foreach ($child in Get-ChildItem -LiteralPath $item.FullName -Force) { $pending.Push($child) }
        }
    }
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'Installed executable missing.' }

}

# The current elevated identity must also own the interactive desktop.
# Do not create a logon task for an alternate administrator's credentials.
if ($mode -eq 'Enable') {
    $session=(Get-Process -Id $PID).SessionId
    if ($session -eq 0) { throw 'Cannot register a resident task from session zero.' }
    $owners=@(
        Get-CimInstance Win32_Process -Filter "Name='explorer.exe' AND SessionId=$session" |
        ForEach-Object {
            $owner=Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid
            if ($owner.ReturnValue -eq 0) { $owner.Sid }
        } | Sort-Object -Unique
    )
    if ($owners.Count -ne 1 -or $owners[0] -cne $sid) {
        throw 'No matching logged-on desktop identity. Automatic startup was not registered.'
    }
}
function Resolve-Sid([string]$user) {
    if ($user -match '^S-1-[0-9-]+$') { return $user }
    return ([Security.Principal.NTAccount]::new($user).Translate([Security.Principal.SecurityIdentifier])).Value
}
function Is-OwnedTask($task) {
    try {
        if ($task.Name -notmatch ('^'+[regex]::Escape($prefix)+'(S-1-[0-9-]+)$')) { return $false }
        $owner=$Matches[1]
        $definition=$task.Definition
        if ($definition.RegistrationInfo.Description -cne $marker -or
            $definition.Actions.Count -ne 1 -or $definition.Triggers.Count -ne 1) { return $false }
        $action=$definition.Actions.Item(1)
        $trigger=$definition.Triggers.Item(1)
        return ($action.Type -eq 0 -and $action.Path -ieq $exe -and
            $action.Arguments -ceq $taskArgument -and $action.WorkingDirectory -ieq $install -and
            $trigger.Type -eq 9 -and (Resolve-Sid $trigger.UserId) -ceq $owner -and
            $definition.Principal.LogonType -eq 3 -and $definition.Principal.RunLevel -eq 1 -and
            (Resolve-Sid $definition.Principal.UserId) -ceq $owner)
    } catch { return $false }
}
function Assert-TaskAcl($task) {
    $acl=[Security.AccessControl.RawSecurityDescriptor]::new($task.GetSecurityDescriptor(5))
    if ($null -eq $acl.DiscretionaryAcl -or $acl.Owner.Value -notin @($admins,$system) -or
        -not ($acl.ControlFlags -band [Security.AccessControl.ControlFlags]::DiscretionaryAclProtected)) {
        throw 'Resident task has an unexpected owner or no DACL.'
    }
    foreach ($ace in $acl.DiscretionaryAcl) {
        if ($ace -isnot [Security.AccessControl.QualifiedAce]) { throw 'Unexpected task ACE.' }
        if ($ace.AceQualifier -eq [Security.AccessControl.AceQualifier]::AccessAllowed -and
            $ace.SecurityIdentifier.Value -notin @($admins,$system)) {
            throw 'Unprivileged access to privileged resident task.'
        }
    }
}
function Assert-TaskSettings($task) {
    $settings=$task.Definition.Settings
    if ($settings.ExecutionTimeLimit -cne 'PT0S' -or
        $settings.MultipleInstances -ne 2 -or $settings.AllowDemandStart -or
        $settings.DisallowStartIfOnBatteries -or $settings.StopIfGoingOnBatteries -or
        -not $task.Definition.Triggers.Item(1).Enabled) {
        throw 'Resident task settings differ from the owned startup definition.'
    }
}
$service=New-Object -ComObject 'Schedule.Service'
$service.Connect()
$folder=$service.GetFolder('\')
if ($mode -eq 'Uninstall') {
    # Preflight every candidate before any task is removed. A matching path
    # and marker are insufficient if a task's security or settings changed.
    $owned=@()
    foreach ($task in $folder.GetTasks(1)) {
        if ($task.Name.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) {
            if (Is-OwnedTask $task) {
                Assert-TaskAcl $task
                Assert-TaskSettings $task
                $owned+=@([pscustomobject]@{ Name=$task.Name; Definition=$task.Definition;
                    Sid=(Resolve-Sid $task.Definition.Principal.UserId);
                    Enabled=$task.Enabled; Sddl=$task.GetSecurityDescriptor(7) })
            } elseif ($task.Definition.RegistrationInfo.Description -ceq $marker) {
                throw 'A purported resident task has a conflicting identity. No tasks were modified.'
            } else { Write-Output 'Preserved an unrelated same-prefix task.' }
        }
    }
    $removed=@()
    try {
        foreach ($record in $owned) {
            $folder.DeleteTask($record.Name,0)
            $removed+=@($record)
        }
    } catch {
        # Best-effort transaction rollback if a later deletion unexpectedly
        # fails. Create-only, exact validated definitions; never overwrite.
        $original=$_
        foreach ($record in $removed) {
            try {
                $record.Definition.Settings.Enabled=$false
                $restored=$folder.RegisterTaskDefinition($record.Name,$record.Definition,18,$record.Sid,$null,3,$record.Sddl)
                if (-not (Is-OwnedTask $restored) -or $restored.Enabled) { throw 'Restored disabled task failed verification.' }
                Assert-TaskAcl $restored
                Assert-TaskSettings $restored
                $restored.Enabled=$record.Enabled
            } catch { Write-Output "Resident rollback failed: $_" }
        }
        throw $original
    }
    exit 0
}
$name=$prefix+$sid
$task=$null
foreach ($entry in $folder.GetTasks(1)) {
    if ($entry.Name -ieq $name) { $task=$entry; break }
}
if ($null -ne $task) {
    if (-not (Is-OwnedTask $task)) { throw 'A conflicting task exists; it was not modified.' }
    Assert-TaskAcl $task
    Assert-TaskSettings $task
    if ($mode -eq 'Disable') {
        $task.Enabled=$false
        if ($task.Enabled) { throw 'Resident login task could not be disabled.' }
        exit 0
    }
    $task.Enabled=$true
    if (-not $task.Enabled) { throw 'Resident login task could not be enabled.' }
    exit 0
}
if ($mode -eq 'Disable') { exit 0 }
$definition=$service.NewTask(0)
$definition.RegistrationInfo.Author='BD Explorer'
$definition.RegistrationInfo.Description=$marker
$definition.Principal.UserId=$sid
$definition.Principal.LogonType=3 # TASK_LOGON_INTERACTIVE_TOKEN, no password
$definition.Principal.RunLevel=1 # TASK_RUNLEVEL_HIGHEST for this admin only
$trigger=$definition.Triggers.Create(9) # TASK_TRIGGER_LOGON
$trigger.UserId=$sid
$trigger.Enabled=$true
$action=$definition.Actions.Create(0) # TASK_ACTION_EXEC
$action.Path=$exe
$action.Arguments=$taskArgument
$action.WorkingDirectory=$install
$settings=$definition.Settings
# Create a disabled task first; a timeout before all checks must never
# leave an unverified elevated login entry active.
$settings.Enabled=$false
$settings.AllowDemandStart=$false
$settings.ExecutionTimeLimit='PT0S'
$settings.MultipleInstances=2 # TASK_INSTANCES_IGNORE_NEW
$settings.DisallowStartIfOnBatteries=$false
$settings.StopIfGoingOnBatteries=$false
# TASK_CREATE | TASK_DONT_ADD_PRINCIPAL_ACE: no overwrite and no extra
# writable ACE for the context principal; only SYSTEM/Administrators own it.
$task=$folder.RegisterTaskDefinition($name,$definition,18,$sid,$null,3,'O:BAG:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)')
try {
    if (-not (Is-OwnedTask $task) -or $task.Enabled) { throw 'New resident task failed disabled identity verification.' }
    Assert-TaskAcl $task
    Assert-TaskSettings $task
    $task.Enabled=$true
    if (-not $task.Enabled) { throw 'New verified resident task could not be enabled.' }
} catch {
    # This call created the exact new registration above; never leave a
    # partially verified elevated login entry active.
    if (Is-OwnedTask $task) {
        $task.Enabled=$false
        $folder.DeleteTask($name,0)
    }
    throw
}
