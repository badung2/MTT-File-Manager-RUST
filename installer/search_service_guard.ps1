# The elevated installer is the only caller. Never trust names alone when
# stopping/deleting a service or executing a binary as LocalSystem.
param(
    [Parameter(Mandatory=$true)][ValidateSet('Prepare','Start','Validate','Uninstall')][string]$Phase,
    [Parameter(Mandatory=$true)][string]$InstallDirectory,
    [Parameter(Mandatory=$true)][string]$ExpectedServiceSha256
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$serviceName = 'MTTFileManagerSearch'
$trustedRoot = [Environment]::GetFolderPath('ProgramFiles')
$expected = Join-Path $trustedRoot 'MTT File Manager'
$exe = Join-Path $expected 'mtt-search-service.exe'
$trustedSids = @(
    'S-1-5-18', 'S-1-5-32-544',
    'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464' # TrustedInstaller
)
$writeRights = [Security.AccessControl.FileSystemRights]::WriteData -bor
    [Security.AccessControl.FileSystemRights]::AppendData -bor
    [Security.AccessControl.FileSystemRights]::WriteExtendedAttributes -bor
    [Security.AccessControl.FileSystemRights]::WriteAttributes -bor
    [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor
    [Security.AccessControl.FileSystemRights]::Delete -bor
    [Security.AccessControl.FileSystemRights]::ChangePermissions -bor
    [Security.AccessControl.FileSystemRights]::TakeOwnership

function Assert-ProtectedItem($Item) {
    if ($Item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Reparse point is not a protected installation object: $($Item.FullName)"
    }
    $acl = Get-Acl -LiteralPath $Item.FullName
    $owner = $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
    if ($owner -notin $trustedSids) { throw "Unsafe installation owner: $($Item.FullName) ($owner)" }
    foreach ($entry in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
        if ($entry.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and
            $entry.IdentityReference.Value -notin $trustedSids -and
            ($entry.FileSystemRights -band $writeRights) -and
            -not ($entry.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly)) {
            throw "Unprivileged write permission on $($Item.FullName): $($entry.IdentityReference.Value)"
        }
    }
}

function Assert-ProtectedTree {
    Assert-ProtectedItem (Get-Item -LiteralPath $trustedRoot -Force)
    # Inspect known path itself before enumerating children. Do not follow a junction.
    $root = Get-Item -LiteralPath $expected -Force -ErrorAction SilentlyContinue
    if (-not $root) {
        if ($Phase -in @('Start','Validate')) { throw 'Installed Program Files directory is missing.' }
        return
    }
    if (-not $root.PSIsContainer) { throw 'Installation path is not a directory.' }
    $pending = [Collections.Generic.Stack[IO.FileSystemInfo]]::new()
    $pending.Push($root)
    while ($pending.Count) {
        $item = $pending.Pop()
        Assert-ProtectedItem $item
        if ($item.PSIsContainer) {
            foreach ($child in Get-ChildItem -LiteralPath $item.FullName -Force) {
                $pending.Push($child)
            }
        }
    }
}

function Assert-ServicePermissions {
    $lines = & "$env:SystemRoot\System32\sc.exe" sdshow $serviceName
    if ($LASTEXITCODE) { throw 'Unable to read search service permissions.' }
    $sddl = @($lines | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[OGDS]:' })
    if ($sddl.Count -ne 1) { throw 'Unexpected search service security descriptor.' }
    $descriptor = [Security.AccessControl.RawSecurityDescriptor]::new($sddl[0])
    if ($null -eq $descriptor.DiscretionaryAcl) { throw 'Search service has no DACL.' }
    # SERVICE_CHANGE_CONFIG, DELETE, WRITE_DAC, WRITE_OWNER, GENERIC_WRITE,
    # GENERIC_ALL. Ordinary users need QUERY_STATUS, not privileged writes.
    $writeMask = 0x500D0002
    foreach ($ace in $descriptor.DiscretionaryAcl) {
        if ($ace -isnot [Security.AccessControl.QualifiedAce]) { throw 'Unsupported search service access entry.' }
        if ($ace.AceQualifier -eq [Security.AccessControl.AceQualifier]::AccessAllowed -and
            $ace.SecurityIdentifier.Value -notin $trustedSids -and ($ace.AccessMask -band $writeMask)) {
            throw "Unprivileged service configuration access for $($ace.SecurityIdentifier.Value). Registration was not modified."
        }
    }
    Write-Host 'Search service configuration DACL verified.'
}

function Get-VerifiedService {
    # CIM errors are not treated as absence. Require exact executable path
    # without arguments and the expected LocalSystem own-process registration.
    $matches = @(Get-CimInstance Win32_Service -Filter "Name='$serviceName'")
    if ($matches.Count -eq 0) { return $null }
    if ($matches.Count -ne 1) { throw 'Ambiguous service registration.' }
    $service = $matches[0]
    $raw = [string]$service.PathName
    $quoted = '"' + $exe + '"'
    if ($raw -ne $quoted -or $service.StartName -notin @('LocalSystem','NT AUTHORITY\SYSTEM') -or
        [string]$service.ServiceType -notmatch 'Own Process' -or $service.StartMode -ne 'Auto') {
        throw 'A service named MTTFileManagerSearch has a different or insecure configuration. It has not been modified.'
    }
    Assert-ServicePermissions
    return $service
}

function Assert-FreshCacheFiles {
    # The service resets regenerable cache files on fresh registration.
    # Never hand it an unexpected directory, reparse point, or user file.
    $cache = 'C:\ProgramData\MTT-File-Manager'
    $root = Get-Item -LiteralPath $cache -Force -ErrorAction SilentlyContinue
    if (-not $root) { return }
    if (-not $root.PSIsContainer -or ($root.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Unsafe existing search cache path; no files were deleted.'
    }
    foreach ($item in Get-ChildItem -LiteralPath $cache -Force) {
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            $item.Name -notmatch '^(search_index\.db(-wal|-shm|-journal)?|hmac_key\.bin(\.tmp)?|index_[A-Z]\.bin(\.tmp)?|security_ids_[A-Z]\.bin(\.tmp)?|disabled_drives\.txt)$') {
            throw "Unexpected existing search cache item: $($item.Name). It has not been deleted."
        }
    }
}

function Stop-VerifiedService {
    $controller = Get-Service -Name $serviceName
    try {
        if ($controller.Status -ne [ServiceProcess.ServiceControllerStatus]::Stopped) {
            if ($controller.Status -ne [ServiceProcess.ServiceControllerStatus]::StopPending) {
                $controller.Stop()
            }
            $controller.WaitForStatus([ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(30))
        }
    } finally { $controller.Dispose() }
}

try {
    if ([IO.Path]::GetFullPath($InstallDirectory).TrimEnd('\') -ne $expected) {
        throw 'BD Explorer must use its exact protected Program Files directory.'
    }
    Assert-ProtectedTree
    $existing = Get-VerifiedService
    switch ($Phase) {
        'Validate' {
            # Read-only trust/service preflight before invoking the installed
            # resident helper during uninstall. Do not stop or delete anything.
        }
        'Prepare' {
            if ($existing) { Stop-VerifiedService }
            else { Assert-FreshCacheFiles }
            if (-not (Test-Path -LiteralPath $expected)) {
                # New install only. No permission changes to an existing directory.
                $acl = [Security.AccessControl.DirectorySecurity]::new()
                $acl.SetAccessRuleProtection($true, $false)
                $admin = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
                $acl.SetOwner($admin)
                foreach ($entry in @(
                    @{Sid='S-1-5-18'; Rights='FullControl'},
                    @{Sid='S-1-5-32-544'; Rights='FullControl'},
                    @{Sid='S-1-5-32-545'; Rights='ReadAndExecute'}
                )) {
                    $rule = [Security.AccessControl.FileSystemAccessRule]::new(
                        [Security.Principal.SecurityIdentifier]::new($entry.Sid),
                        [Security.AccessControl.FileSystemRights]$entry.Rights,
                        [Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit',
                        [Security.AccessControl.PropagationFlags]::None,
                        [Security.AccessControl.AccessControlType]::Allow)
                    $acl.AddAccessRule($rule)
                }
                $null = [IO.Directory]::CreateDirectory($expected, $acl)
                Assert-ProtectedItem (Get-Item -LiteralPath $expected -Force)
            }
        }
        'Start' {
            if ((Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash -ne $ExpectedServiceSha256) {
                throw 'Installed search service executable hash mismatch.'
            }
            if (-not $existing) {
                Assert-FreshCacheFiles
                Remove-Item Env:MTT_SEARCH_ALLOW_UNSAFE_SERVICE_INSTALL -ErrorAction SilentlyContinue
                & $exe install
                if ($LASTEXITCODE -ne 0) { throw 'Search service installation failed.' }
            }
            $registered = Get-VerifiedService
            if (-not $registered) { throw 'Search service did not register.' }
            # Rename the display label only, after checking protected binary,
            # exact path/LocalSystem account and DACL. Preserve ID and cache.
            $displayName = 'BD Explorer Search Indexer'
            if ($registered.DisplayName -ne $displayName) {
                & "$env:SystemRoot\System32\sc.exe" config $serviceName displayname= $displayName
                if ($LASTEXITCODE) { throw 'Search service display name update failed.' }
                $registered = Get-VerifiedService
                if (-not $registered -or $registered.DisplayName -ne $displayName) {
                    throw 'Search service display name did not update.'
                }
            }
            $controller = Get-Service -Name $serviceName
            try {
                if ($controller.Status -eq [ServiceProcess.ServiceControllerStatus]::Stopped) {
                    $controller.Start()
                }
                $controller.WaitForStatus([ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(30))
            } finally { $controller.Dispose() }
            if (-not (Get-VerifiedService) -or (Get-Service -Name $serviceName).Status -ne 'Running') {
                throw 'Search service did not remain running.'
            }
        }
        'Uninstall' {
            if ($existing) {
                Stop-VerifiedService
                if (-not (Get-VerifiedService)) { return }
                & "$env:SystemRoot\System32\sc.exe" delete $serviceName
                if ($LASTEXITCODE -ne 0) { throw 'Search service removal failed.' }
                for ($attempt=0;$attempt -lt 60;$attempt++) {
                    if (-not (Get-VerifiedService)) { break }
                    Start-Sleep -Milliseconds 500
                }
                if (Get-VerifiedService) { throw 'Search service is still registered.' }
            }
        }
    }
    Write-Output "MTT search service guard $Phase succeeded."
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
