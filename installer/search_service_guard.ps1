# The elevated installer is the only caller. Never trust names alone when
# stopping/deleting a service or executing a binary as LocalSystem.
param(
    [Parameter(Mandatory=$true)][ValidateSet('Prepare','Start','Validate','Uninstall','CloseResident','CloseResidentForce')][string]$Phase,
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

function Close-ResidentApplication([bool]$ForceUnresponsive) {
    if (-not (Get-Process -Name 'mtt-file-manager' -ErrorAction SilentlyContinue)) { return 0 }
    # Use the same explicit Exit as the tray menu, not WM_CLOSE (which hides).
    # Hold a verified process handle across waiting and any explicit force action.
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class BdResidentSetupClose {
    const uint QueryAndWait = 0x101000;
    const uint Terminate = 0x0001;
    const uint WindowClose = 0x0010;
    const uint TrayExit = 0x8038;
    const string MainWindow = "MTT.FileManager.MainWindow";
    const string Exiting = "MTT.FileManager.Exiting";
    delegate bool WindowCallback(IntPtr hwnd, IntPtr state);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr OpenProcess(uint access, bool inheritHandle, uint pid);
    [DllImport("kernel32.dll", EntryPoint = "QueryFullProcessImageNameW", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool QueryImage(IntPtr process, uint flags, StringBuilder path, ref uint capacity);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool ProcessIdToSessionId(uint pid, out uint session);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern uint WaitForSingleObject(IntPtr process, uint milliseconds);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool CloseHandle(IntPtr process);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool TerminateProcess(IntPtr process, uint exitCode);
    [DllImport("user32.dll")]
    static extern bool EnumWindows(WindowCallback callback, IntPtr state);
    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll", EntryPoint = "GetPropW", CharSet = CharSet.Unicode)]
    static extern IntPtr GetProp(IntPtr hwnd, string property);
    [DllImport("user32.dll")]
    static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW", SetLastError = true)]
    static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint msg, IntPtr wp, IntPtr lp,
        uint flags, uint timeout, out UIntPtr result);

    sealed class Target {
        public uint Pid;
        public IntPtr Handle;
        public bool Acknowledged;
    }
    static bool Alive(IntPtr handle) {
        uint status = WaitForSingleObject(handle, 0);
        if (status == 0) return false;
        if (status == 258) return true;
        throw new Win32Exception(Marshal.GetLastWin32Error());
    }
    static bool ImageMatches(IntPtr handle, string expected) {
        var path = new StringBuilder(32768);
        uint length = (uint)path.Capacity;
        if (!QueryImage(handle, 0, path, ref length)) {
            if (!Alive(handle)) return false;
            throw new Win32Exception(Marshal.GetLastWin32Error());
        }
        return String.Equals(path.ToString(), expected, StringComparison.OrdinalIgnoreCase);
    }
    static List<IntPtr> Windows(uint pid) {
        var found = new List<IntPtr>();
        EnumWindows(delegate(IntPtr hwnd, IntPtr state) {
            uint owner;
            if (GetWindowThreadProcessId(hwnd, out owner) != 0 && owner == pid)
                found.Add(hwnd);
            return true;
        }, IntPtr.Zero);
        return found;
    }
    static bool SameOwner(IntPtr hwnd, Target target) {
        uint pid;
        return GetWindowThreadProcessId(hwnd, out pid) != 0 && pid == target.Pid && Alive(target.Handle);
    }
    static bool AlreadyExiting(Target target) {
        if (target.Acknowledged) return true;
        foreach (IntPtr window in Windows(target.Pid))
            if (SameOwner(window, target) && GetProp(window, Exiting) != IntPtr.Zero) return true;
        return false;
    }
    static void RequestExit(Target target, Stopwatch clock) {
        if (!Alive(target.Handle) || target.Acknowledged) return;
        var windows = Windows(target.Pid);
        bool hasRoot = windows.Exists(window => SameOwner(window, target) && GetProp(window, MainWindow) != IntPtr.Zero);
        foreach (IntPtr window in windows) {
            if (clock.ElapsedMilliseconds >= 2000 || !SameOwner(window, target)) continue;
            bool root = GetProp(window, MainWindow) != IntPtr.Zero;
            if (hasRoot ? !root : !IsWindowVisible(window)) continue;
            if (GetProp(window, Exiting) != IntPtr.Zero) {
                target.Acknowledged = true;
                return;
            }
            UIntPtr reply;
            // ABORTIFHUNG | ERRORONEXIT. A root must explicitly acknowledge Exit.
            IntPtr sent = SendMessageTimeout(window, root ? TrayExit : WindowClose,
                IntPtr.Zero, IntPtr.Zero, 0x22, 400, out reply);
            if (sent != IntPtr.Zero && (!root || reply.ToUInt64() == 1)) {
                target.Acknowledged = true;
                if (root) return;
            }
        }
    }
    public static int Run(string expected, bool allowForce) {
        var targets = new List<Target>();
        var clock = Stopwatch.StartNew();
        uint session = (uint)Process.GetCurrentProcess().SessionId;
        try {
            foreach (Process process in Process.GetProcessesByName("mtt-file-manager")) {
                using (process) {
                    uint pid = (uint)process.Id;
                    IntPtr handle = OpenProcess(QueryAndWait, false, pid);
                    if (handle == IntPtr.Zero) continue; // Exited or inaccessible; Setup keeps the file-in-use check.
                    try {
                        if (!Alive(handle) || !ImageMatches(handle, expected)) continue;
                        uint ownerSession;
                        if (!ProcessIdToSessionId(pid, out ownerSession)) {
                            if (!Alive(handle)) continue;
                            throw new Win32Exception(Marshal.GetLastWin32Error());
                        }
                        if (ownerSession != session)
                            throw new InvalidOperationException("Installed BD Explorer is active in another Windows session.");
                        targets.Add(new Target { Pid = pid, Handle = handle });
                        handle = IntPtr.Zero;
                    } finally { if (handle != IntPtr.Zero) CloseHandle(handle); }
                }
            }
            clock.Restart();
            long gracefulBudget = allowForce ? 3500 : 11000;
            do {
                foreach (Target target in targets) RequestExit(target, clock);
                if (!targets.Exists(target => Alive(target.Handle))) {
                    Console.WriteLine("BD Explorer resident shutdown: " + targets.Count + " exact-path process(es) exited without force.");
                    return 0;
                }
                Thread.Sleep(80);
            } while (clock.ElapsedMilliseconds < gracefulBudget);

            // Explicit Exit may be waiting for file copy/delete/conflict handling.
            // Never force such a process, even on the opted-in retry.
            if (targets.Exists(target => Alive(target.Handle) && AlreadyExiting(target))) {
                Console.WriteLine("BD Explorer resident shutdown: an application acknowledged Exit and is still working.");
                return 41;
            }
            if (!allowForce) return 42;
            foreach (Target target in targets) {
                if (!Alive(target.Handle)) continue;
                if (AlreadyExiting(target)) return 41;
                IntPtr terminate = OpenProcess(QueryAndWait | Terminate, false, target.Pid);
                if (terminate == IntPtr.Zero) {
                    if (!Alive(target.Handle)) continue;
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                }
                try {
                    if (!Alive(terminate)) continue;
                    if (!ImageMatches(terminate, expected))
                        throw new InvalidOperationException("Resident process image changed.");
                    if (!TerminateProcess(terminate, 1) && Alive(terminate))
                        throw new Win32Exception(Marshal.GetLastWin32Error());
                    Console.WriteLine("BD Explorer resident shutdown: forced verified unresponsive PID " + target.Pid + ".");
                } finally { CloseHandle(terminate); }
            }
            clock.Restart();
            while (targets.Exists(target => Alive(target.Handle)) && clock.ElapsedMilliseconds < 3000)
                Thread.Sleep(50);
            return targets.Exists(target => Alive(target.Handle)) ? 42 : 0;
        } finally {
            foreach (Target target in targets) CloseHandle(target.Handle);
        }
    }
}
'@
    return [BdResidentSetupClose]::Run((Join-Path $expected 'mtt-file-manager.exe'), $ForceUnresponsive)
}

try {
    if ([IO.Path]::GetFullPath($InstallDirectory).TrimEnd('\') -ne $expected) {
        throw 'BD Explorer must use its exact protected Program Files directory.'
    }
    Assert-ProtectedTree
    $existing = Get-VerifiedService
    switch ($Phase) {
        'CloseResident' { exit (Close-ResidentApplication $false) }
        'CloseResidentForce' { exit (Close-ResidentApplication $true) }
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
