# The elevated installer is the only caller. Never trust names alone when
# stopping/deleting a service or executing a binary as LocalSystem.
param(
    [Parameter(Mandatory=$true)][ValidateSet('Prepare','Start','Validate','Uninstall','CloseResident','CloseResidentForce','FinalizeMigration')][string]$Phase,
    [Parameter(Mandatory=$true)][string]$InstallDirectory,
    [Parameter(Mandatory=$true)][string]$ExpectedServiceSha256,
    [string]$ExpectedAppSha256=''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$serviceName = 'MTTFileManagerSearch'
$trustedRoot = [Environment]::GetFolderPath('ProgramFiles')
$expected = Join-Path $trustedRoot 'BD Explorer'
$exe = Join-Path $expected 'BDExplorerSearchService.exe'
$app = Join-Path $expected 'BDExplorer.exe'
$legacyRoot = Join-Path $trustedRoot 'MTT File Manager'
$legacyExe = Join-Path $legacyRoot 'mtt-search-service.exe'
$legacyApp = Join-Path $legacyRoot 'mtt-file-manager.exe'
$registration = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{E3A9F1B2-7C4D-4E5F-8A1B-2C3D4E5F6A7B}_is1'
$productKey = 'HKLM:\SOFTWARE\MTT-File-Manager'
$migrationMarker = 'LegacyMigrationUninstaller'
$migrationRunningMarker = 'LegacyMigrationServiceWasRunning'
$legacyMigration = $null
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

function Assert-ProtectedTree([string]$Directory,[bool]$Required=$false) {
    Assert-ProtectedItem (Get-Item -LiteralPath $trustedRoot -Force)
    # Inspect known path itself before enumerating children. Do not follow a junction.
    $root = Get-Item -LiteralPath $Directory -Force -ErrorAction SilentlyContinue
    if (-not $root) {
        if ($Required) { throw 'Installed Program Files directory is missing.' }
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

# Windows PowerShell 5 throws for Get-ItemPropertyValue on an existing key
# with an absent value, even with -ErrorAction SilentlyContinue. Open the
# exact machine key read-only: null means absent, not access denied.
function Get-OptionalMachineRegistryValue([string]$LiteralPath,[string]$Name) {
    if (-not $LiteralPath.StartsWith('HKLM:\',[StringComparison]::OrdinalIgnoreCase)) {
        throw 'Unexpected non-machine registry path.'
    }
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($LiteralPath.Substring(6),$false)
    if ($null -eq $key) { return $null }
    try { return $key.GetValue($Name,$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) }
    finally { $key.Dispose() }
}

# A directory name alone is not ownership. The existing, exact AppId
# registry entry (or a durable marker written only after that verification)
# authorizes migration from the single protected legacy location.
function Get-LegacyMigration {
    $marker = Get-OptionalMachineRegistryValue $productKey $migrationMarker
    if ($marker -and [string]$marker -notmatch '^unins[0-9]{3}\.exe$') {
        throw 'Invalid legacy migration marker.'
    }
    if (Test-Path -LiteralPath $registration) {
        $prior = Get-OptionalMachineRegistryValue $registration InstallLocation
        if (-not $prior) { $prior = Get-OptionalMachineRegistryValue $registration 'Inno Setup: App Path' }
        if (-not $prior) { throw 'Existing product registration has no verified installation directory.' }
        $prior = [IO.Path]::GetFullPath([string]$prior).TrimEnd('\')
        if ($prior -ne $expected -and $prior -ne $legacyRoot) {
            throw 'Existing installation uses an unsupported custom directory. No legacy files or registration were modified.'
        }
        if ($prior -eq $legacyRoot) {
            $uninstall = Get-ItemPropertyValue -LiteralPath $registration -Name UninstallString
            $pattern = '^"' + [regex]::Escape($legacyRoot+'\') + '(unins[0-9]{3}\.exe)"$'
            if ([string]$uninstall -match $pattern) { $uninstallerName = $Matches[1] }
            else { throw 'Legacy uninstaller registration does not identify the owned protected directory.' }
            if ($marker -and $marker -ne $uninstallerName) { throw 'Conflicting legacy migration marker.' }
            return [pscustomobject]@{ Uninstaller=$uninstallerName; FromRegistration=$true }
        }
    }
    if ($marker) { return [pscustomobject]@{ Uninstaller=[string]$marker; FromRegistration=$false } }
    return $null
}

function Save-LegacyMigration($Existing) {
    if (-not $legacyMigration -or -not $legacyMigration.FromRegistration) { return }
    if (-not (Test-Path -LiteralPath $productKey)) { throw 'Legacy product settings registration is absent.' }
    New-ItemProperty -LiteralPath $productKey -Name $migrationMarker -Value $legacyMigration.Uninstaller -PropertyType String -Force | Out-Null
    if ($null -eq (Get-OptionalMachineRegistryValue $productKey $migrationRunningMarker)) {
        $running = [int]($null -ne $Existing -and $Existing.State -eq 'Running')
        New-ItemProperty -LiteralPath $productKey -Name $migrationRunningMarker -Value $running -PropertyType DWord -Force | Out-Null
    }
    Write-Output 'Verified legacy installation migration marker saved.'
}

function Assert-InstalledHashes {
    if ($ExpectedAppSha256 -notmatch '^[0-9a-fA-F]{64}$' -or
        (Get-FileHash -LiteralPath $app -Algorithm SHA256).Hash -ne $ExpectedAppSha256 -or
        (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash -ne $ExpectedServiceSha256) {
        throw 'Installed BD Explorer executable or service hash mismatch.'
    }
}

function Copy-LegacyRuntime {
    # This optional DLL was installed by the user, not redistributed by Setup.
    # Preserve it byte-for-byte only from the verified protected old install.
    if (-not $legacyMigration) { return }
    $source = Join-Path $legacyRoot 'libmpv-2.dll'
    $target = Join-Path $expected 'libmpv-2.dll'
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { return }
    Assert-ProtectedItem (Get-Item -LiteralPath $source -Force)
    if (-not (Test-Path -LiteralPath $target)) {
        [IO.File]::Copy($source,$target,$false)
        # Preserve the protected destination's inheritance and establish the
        # trusted Administrators owner on the just-created runtime copy.
        $runtimeAcl=Get-Acl -LiteralPath $target
        $runtimeAcl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
        Set-Acl -LiteralPath $target -AclObject $runtimeAcl
        Assert-ProtectedItem (Get-Item -LiteralPath $target -Force)
    }
    if ((Test-Path -LiteralPath $target -PathType Leaf) -and
        (Get-FileHash -LiteralPath $source).Hash -eq (Get-FileHash -LiteralPath $target).Hash) {
        Write-Host 'Optional user-provided video runtime preserved byte-for-byte.'
    } else {
        Write-Host 'Conflicting optional video runtime preserved in both locations; no overwrite.'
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
    $ownedLegacy = $null -ne $legacyMigration -and $raw -eq ('"' + $legacyExe + '"')
    if (($raw -ne $quoted -and -not $ownedLegacy) -or $service.StartName -notin @('LocalSystem','NT AUTHORITY\SYSTEM') -or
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
    if (-not (Get-Process -Name 'mtt-file-manager','BDExplorer' -ErrorAction SilentlyContinue)) { return 0 }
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
        public string Expected;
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
    public static int Run(string[] expected, bool allowForce) {
        var targets = new List<Target>();
        var clock = Stopwatch.StartNew();
        uint session = (uint)Process.GetCurrentProcess().SessionId;
        try {
            // Only the two exact protected executable paths supplied by the
            // verified installer count; a same basename elsewhere is untouched.
            var seen = new HashSet<uint>();
            foreach (string path in expected)
            foreach (Process process in Process.GetProcessesByName(System.IO.Path.GetFileNameWithoutExtension(path))) {
                using (process) {
                    uint pid = (uint)process.Id;
                    if (seen.Contains(pid)) continue;
                    IntPtr handle = OpenProcess(QueryAndWait, false, pid);
                    if (handle == IntPtr.Zero) continue; // Exited or inaccessible; Setup keeps the file-in-use check.
                    try {
                        if (!Alive(handle) || !ImageMatches(handle, path)) continue;
                        seen.Add(pid);
                        uint ownerSession;
                        if (!ProcessIdToSessionId(pid, out ownerSession)) {
                            if (!Alive(handle)) continue;
                            throw new Win32Exception(Marshal.GetLastWin32Error());
                        }
                        if (ownerSession != session)
                            throw new InvalidOperationException("Installed BD Explorer is active in another Windows session.");
                        targets.Add(new Target { Pid = pid, Handle = handle, Expected = path });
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
                    if (!ImageMatches(terminate, target.Expected))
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
    $paths = @($app)
    if ($legacyMigration) { $paths += $legacyApp }
    return [BdResidentSetupClose]::Run([string[]]$paths, $ForceUnresponsive)
}


function Set-VerifiedServiceImage($Service,[string]$Path) {
    # ChangeServiceConfig through the supported CIM method preserves the SCM
    # identity, LocalSystem account, automatic mode, DACL and search cache.
    $result = Invoke-CimMethod -InputObject $Service -MethodName Change -Arguments @{ PathName = ('"'+$Path+'"') }
    if ($result.ReturnValue -ne 0) { throw "Search service image change failed: $($result.ReturnValue)." }
    $registered = Get-VerifiedService
    if (-not $registered -or $registered.PathName -ne ('"'+$Path+'"')) {
        throw 'Search service image path did not update to the verified file.'
    }
    return $registered
}

function Start-VerifiedService {
    $controller = Get-Service -Name $serviceName
    try {
        if ($controller.Status -eq [ServiceProcess.ServiceControllerStatus]::Stopped) { $controller.Start() }
        $controller.WaitForStatus([ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(30))
    } finally { $controller.Dispose() }
    if (-not (Get-VerifiedService) -or (Get-Service -Name $serviceName).Status -ne 'Running') {
        throw 'Search service did not remain running.'
    }
}

function Remove-LegacyFile([string]$Relative) {
    $path = Join-Path $legacyRoot $Relative
    $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return }
    if ($item.PSIsContainer) { throw 'Expected a known legacy product file, not a directory.' }
    Assert-ProtectedItem $item
    [IO.File]::Delete($path)
    if (Test-Path -LiteralPath $path) { throw 'Known legacy product file could not be removed.' }
}

# A taskbar shortcut is per-user data, not an installer-owned file. The old
# app must remain until this exact interactive profile's pins have migrated.
# Hold the actual directory/file objects without following reparse points or
# reopening a user-writable path for the privileged write.
function Initialize-PinnedShortcutHandle {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Text;
using System.Runtime.InteropServices;
using System.ComponentModel;
using Microsoft.Win32.SafeHandles;
public static class BdPinnedShortcutHandle {
    [StructLayout(LayoutKind.Sequential)] struct Info {
        public uint Attr, CreateLo, CreateHi, AccessLo, AccessHi, WriteLo, WriteHi,
            Volume, SizeHi, SizeLo, Links, IndexHi, IndexLo;
    }
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,ExactSpelling=true,SetLastError=true)]
    static extern SafeFileHandle CreateFileW(string path,uint access,uint share,IntPtr security,uint creation,uint flags,IntPtr template);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetFileInformationByHandle(SafeFileHandle handle,out Info info);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,ExactSpelling=true,SetLastError=true)]
    static extern uint GetFinalPathNameByHandleW(SafeFileHandle handle,StringBuilder path,uint size,uint flags);
    static SafeFileHandle Open(string path,bool directory,bool write) {
        // Do not follow a reparse point. Directory handles deny delete;
        // file handles allow reading but deny concurrent writes and renames.
        SafeFileHandle h=CreateFileW(path,directory?0x80u:(write?0xC0000000u:0x80000000u),directory?3u:1u,
            IntPtr.Zero,3,0x00200000u|(directory?0x02000000u:0u),IntPtr.Zero);
        if(h.IsInvalid){int e=Marshal.GetLastWin32Error();h.Dispose();throw new Win32Exception(e);}
        try {
            Info i;
            if(!GetFileInformationByHandle(h,out i))throw new Win32Exception(Marshal.GetLastWin32Error());
            if((i.Attr&0x400u)!=0 || ((i.Attr&16u)!=0)!=directory || (!directory&&i.Links!=1))
                throw new IOException("Unsafe pinned shortcut object: "+path);
            StringBuilder actual=new StringBuilder(32768);
            uint length=GetFinalPathNameByHandleW(h,actual,(uint)actual.Capacity,0);
            if(length==0||length>=actual.Capacity||!actual.ToString().StartsWith(@"\\?\"))
                throw new IOException("Cannot verify pinned shortcut path: "+path);
            string resolved=actual.ToString().Substring(4).TrimEnd('\\');
            if(!String.Equals(resolved,Path.GetFullPath(path).TrimEnd('\\'),StringComparison.OrdinalIgnoreCase))
                throw new IOException("Pinned shortcut path escaped: "+path);
            return h;
        } catch {h.Dispose();throw;}
    }
    public static SafeFileHandle Directory(string path){return Open(path,true,false);}
    public static SafeFileHandle FileRead(string path){return Open(path,false,false);}
    public static SafeFileHandle FileWrite(string path){return Open(path,false,true);}
}
'@
}
function Get-PinLinkFields($Shortcut) {
    [pscustomobject]@{Target=[string]$Shortcut.TargetPath;Working=[string]$Shortcut.WorkingDirectory;
        Args=[string]$Shortcut.Arguments;Description=[string]$Shortcut.Description;Icon=[string]$Shortcut.IconLocation;
        Hotkey=[string]$Shortcut.Hotkey;WindowStyle=[int]$Shortcut.WindowStyle}
}
function Test-PinIconMatch([string]$A,[string]$B) {
    if($A -ieq $B){return $true}
    $i=$A.LastIndexOf(',');$j=$B.LastIndexOf(',')
    if($i -lt 0 -or $j -lt 0){return $false}
    $x=0;$y=0
    return ($A.Substring(0,$i) -ieq $B.Substring(0,$j) -and
        [int]::TryParse($A.Substring($i+1).Trim(),[ref]$x) -and
        [int]::TryParse($B.Substring($j+1).Trim(),[ref]$y) -and $x -eq $y)
}
function Assert-PinLinkFields($Actual,$Expected) {
    if($Actual.Target -ine $Expected.Target -or $Actual.Working -ine $Expected.Working -or
        $Actual.Args -cne $Expected.Args -or $Actual.Description -cne $Expected.Description -or
        $Actual.Hotkey -cne $Expected.Hotkey -or $Actual.WindowStyle -ne $Expected.WindowStyle -or
        -not (Test-PinIconMatch $Actual.Icon $Expected.Icon)) {
        throw 'Pinned shortcut target or user metadata verification failed.'
    }
}
function Read-HeldPinBytes([IO.FileStream]$Stream) {
    if($Stream.Length -lt 1 -or $Stream.Length -gt 16777216){throw 'Unsupported pinned shortcut size.'}
    $bytes=[byte[]]::new([int]$Stream.Length)
    $Stream.Position=0
    $at=0
    while($at -lt $bytes.Length){
        $n=$Stream.Read($bytes,$at,$bytes.Length-$at)
        if($n -le 0){throw 'Pinned shortcut read ended early.'}
        $at+=$n
    }
    return ,$bytes
}
function Get-PinBytesHash([byte[]]$Bytes) {
    $sha=[Security.Cryptography.SHA256]::Create()
    try {return [Convert]::ToBase64String($sha.ComputeHash($Bytes))}
    finally {$sha.Dispose()}
}
function Write-HeldPinBytes([IO.FileStream]$Stream,[byte[]]$Bytes) {
    $Stream.Position=0
    $Stream.Write($Bytes,0,$Bytes.Length)
    $Stream.SetLength($Bytes.Length)
    $Stream.Flush($true)
    if((Get-PinBytesHash (Read-HeldPinBytes $Stream)) -cne (Get-PinBytesHash $Bytes)){
        throw 'Pinned shortcut byte readback failed.'
    }
}
function Move-VerifiedPinnedShortcut([string]$Path,[string]$Sid,$Shell,[bool]$VerifyOnly) {
    # Read metadata from the actual link with a read-only non-delete handle.
    # COM may deny sharing with writers, so keep it out of the write phase.
    $h=[BdPinnedShortcutHandle]::FileRead($Path)
    $read=$null
    try {
        $read=[IO.FileStream]::new($h,[IO.FileAccess]::Read)
        $owner=$read.GetAccessControl().GetOwner([Security.Principal.SecurityIdentifier]).Value
        if($owner -ne $Sid -and $owner -notin $trustedSids){throw 'Pinned shortcut is not owned by the current user or a trusted owner.'}
        $old=Get-PinLinkFields ($Shell.CreateShortcut($Path))
        if($old.Target -ine $legacyApp){return $false}
        if($VerifyOnly){throw 'An exact legacy pinned shortcut remains; old application was retained.'}
        [byte[]]$original=Read-HeldPinBytes $read
    } finally {if($read){$read.Dispose()}else{$h.Dispose()}}
    $handle=$null;$stream=$null;$stage=$null;$backup=$null;$retainBackup=$false
    try {
        $handle=[BdPinnedShortcutHandle]::FileWrite($Path)
        $stream=[IO.FileStream]::new($handle,[IO.FileAccess]::ReadWrite)
        if($stream.GetAccessControl().GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $owner -or
            (Get-PinBytesHash (Read-HeldPinBytes $stream)) -cne (Get-PinBytesHash $original)){
            throw 'Pinned shortcut changed between the verified read and write phases.'
        }
        $stage=Join-Path $expected ('.bd-pin-'+[Guid]::NewGuid().ToString('N')+'.lnk')
        $backup=$stage+'.original'
        # Retain original bytes in the protected installer directory until
        # replacement bytes and the actual current pin can be read back.
        [IO.File]::WriteAllBytes($backup,$original)
        [IO.File]::WriteAllBytes($stage,$original)
        $clone=$Shell.CreateShortcut($stage)
        Assert-PinLinkFields (Get-PinLinkFields $clone) $old
        $wanted=[pscustomobject]@{Target=$app;Working=$old.Working;Args=$old.Args;Description=$old.Description;
            Icon=$old.Icon;Hotkey=$old.Hotkey;WindowStyle=$old.WindowStyle}
        if($wanted.Working -ieq $legacyRoot){$wanted.Working=$expected}
        $comma=$wanted.Icon.LastIndexOf(',')
        if($comma -ge 0 -and $wanted.Icon.Substring(0,$comma) -ieq $legacyApp){
            $wanted.Icon=$app+$wanted.Icon.Substring($comma)
        } elseif($wanted.Icon -ieq $legacyApp) {$wanted.Icon=$app}
        $clone.TargetPath=$wanted.Target
        if($wanted.Working -ine $old.Working){$clone.WorkingDirectory=$wanted.Working}
        if($wanted.Icon -ine $old.Icon){$clone.IconLocation=$wanted.Icon}
        $clone.Save()
        Assert-PinLinkFields (Get-PinLinkFields ($Shell.CreateShortcut($stage))) $wanted
        [byte[]]$new=[IO.File]::ReadAllBytes($stage)
        if($new.Length -lt 1 -or $new.Length -gt 16777216){throw 'Invalid staged pinned shortcut.'}
        try {Write-HeldPinBytes $stream $new}
        catch {
            $failure=$_
            try {Write-HeldPinBytes $stream $original}
            catch {$retainBackup=$true;[Console]::Error.WriteLine('Original pin backup retained: '+$backup)}
            throw $failure
        }
        $stream.Dispose();$stream=$null;$handle=$null
        # Independently reopen only the same exact path for readback. Check
        # owner, bytes, and real link properties; keep the old app if changed.
        $readbackHandle=$null;$readback=$null
        try {
            $readbackHandle=[BdPinnedShortcutHandle]::FileRead($Path)
            $readback=[IO.FileStream]::new($readbackHandle,[IO.FileAccess]::Read)
            if($readback.GetAccessControl().GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $owner -or
                (Get-PinBytesHash (Read-HeldPinBytes $readback)) -cne (Get-PinBytesHash $new)){
                throw 'Pinned shortcut byte or owner readback changed.'
            }
            Assert-PinLinkFields (Get-PinLinkFields ($Shell.CreateShortcut($Path))) $wanted
        } catch {
            # A user/other process could have replaced the path after the
            # write handle closed. Do not overwrite that new object. Retain
            # backup and legacy executable for safe recovery instead.
            $retainBackup=$true
            [Console]::Error.WriteLine('Original pin backup retained: '+$backup)
            throw
        } finally {if($readback){$readback.Dispose()}elseif($readbackHandle){$readbackHandle.Dispose()}}
        Write-Host ('Verified pinned shortcut repointed to new executable: '+$Path)
        return $true
    } finally {
        if($stream){$stream.Dispose()}elseif($handle){$handle.Dispose()}
        if($stage -and [IO.File]::Exists($stage)){[IO.File]::Delete($stage)}
        if(-not $retainBackup -and $backup -and [IO.File]::Exists($backup)){[IO.File]::Delete($backup)}
    }
}
function Update-VerifiedInteractivePins {
    $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
    try {$sid=$identity.User.Value}finally{$identity.Dispose()}
    $session=(Get-Process -Id $PID).SessionId
    if($session -lt 1){throw 'No verified interactive installation session; legacy files retained.'}
    $explorers=@(Get-CimInstance Win32_Process -Filter "Name='explorer.exe' AND SessionId=$session" |
        Where-Object {$_.ExecutablePath -ieq (Join-Path $env:SystemRoot 'explorer.exe')})
    $verified=$false
    foreach($explorer in $explorers){
        $owner=Invoke-CimMethod -InputObject $explorer -MethodName GetOwnerSid
        if($owner.ReturnValue -eq 0 -and $owner.Sid -eq $sid){$verified=$true;break}
    }
    if(-not $verified){throw 'Setup account does not own the interactive Explorer session; legacy files retained.'}
    $registeredProfile=Get-OptionalMachineRegistryValue ("HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\"+$sid) 'ProfileImagePath'
    if(-not $registeredProfile){throw 'Current interactive profile registration is missing.'}
    $profile=[IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables([string]$registeredProfile)).TrimEnd('\')
    $roaming=[Environment]::GetFolderPath('ApplicationData')
    if(-not $roaming -or $profile -notmatch '^[A-Za-z]:\\' -or
        [IO.Path]::GetFullPath($roaming).TrimEnd('\') -ine (Join-Path $profile 'AppData\Roaming')){
        throw 'Cannot verify current interactive AppData path; legacy files retained.'
    }
    $pinDir=Join-Path $roaming 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'
    Write-Host "Verified current interactive pin profile SID=$sid session=$session path=$pinDir"
    Initialize-PinnedShortcutHandle
    $root=[IO.Path]::GetPathRoot($pinDir)
    $held=[Collections.Generic.List[Microsoft.Win32.SafeHandles.SafeFileHandle]]::new()
    try {
        $held.Add([BdPinnedShortcutHandle]::Directory($root))
        $path=$root
        foreach($part in $pinDir.Substring($root.Length).Split('\')){
            $path=Join-Path $path $part
            try {$item=Get-Item -LiteralPath $path -Force -ErrorAction Stop}
            catch [System.Management.Automation.ItemNotFoundException] {
                Write-Host 'Verified current interactive pinned directory does not exist.'
                return
            }
            if(-not $item.PSIsContainer){throw 'Unexpected pinned directory object or path.'}
            $held.Add([BdPinnedShortcutHandle]::Directory($path))
            $dirOwner=(Get-Acl -LiteralPath $path).GetOwner([Security.Principal.SecurityIdentifier]).Value
            if($dirOwner -ne $sid -and $dirOwner -notin $trustedSids){throw 'Unverified pinned directory owner.'}
        }
        $shell=New-Object -ComObject WScript.Shell
        $count=0
        foreach($pin in Get-ChildItem -LiteralPath $pinDir -Filter '*.lnk' -File -Force -ErrorAction Stop){
            if($pin.DirectoryName -ine $pinDir -or $pin.Extension -ine '.lnk'){throw 'Unexpected enumerated shortcut path.'}
            if(Move-VerifiedPinnedShortcut $pin.FullName $sid $shell $false){$count++}
        }
        # A second exact scan closes the old-path cleanup gate. An unreadable,
        # changed or newly created legacy target keeps the verified old app.
        foreach($pin in Get-ChildItem -LiteralPath $pinDir -Filter '*.lnk' -File -Force -ErrorAction Stop){
            if($pin.DirectoryName -ine $pinDir -or $pin.Extension -ine '.lnk'){throw 'Unexpected enumerated shortcut path.'}
            $null=Move-VerifiedPinnedShortcut $pin.FullName $sid $shell $true
        }
        Write-Host "Verified interactive pinned shortcut migration: $count exact legacy links repointed; no exact old target remains."
    } finally {for($i=$held.Count-1;$i -ge 0;$i--){$held[$i].Dispose()}}
}

function Complete-LegacyMigration {
    if (-not $legacyMigration) { return }
    Assert-InstalledHashes
    $registered = Get-VerifiedService
    if (-not $registered -or $registered.PathName -ne ('"'+$exe+'"') -or $registered.State -ne 'Running') {
        throw 'New protected service must run before legacy cleanup.'
    }
    if (@(Get-CimInstance Win32_Process -Filter "Name='mtt-file-manager.exe'" |
        Where-Object { $_.ExecutablePath -ieq $legacyApp }).Count) {
        throw 'Legacy product is running again; old files were not removed.'
    }
    # The embedded scheduler migration has to finish for every owned legacy
    # task. Independently reject a remaining exact old action before deleting
    # the executable; do not inspect other users' profile folders.
    $scheduler = New-Object -ComObject 'Schedule.Service'
    $scheduler.Connect()
    foreach ($task in $scheduler.GetFolder('\').GetTasks(1)) {
        if ($task.Name.StartsWith('BDExplorer-Resident-',[StringComparison]::OrdinalIgnoreCase) -and
            $task.Definition.RegistrationInfo.Description -ceq 'BD Explorer resident login (E3A9F1B2-7C4D-4E5F-8A1B-2C3D4E5F6A7B)') {
            for($actionIndex=1;$actionIndex -le $task.Definition.Actions.Count;$actionIndex++){
                $action=$task.Definition.Actions.Item($actionIndex)
                if ($action.Type -eq 0 -and $action.Path -ieq $legacyApp) {
                    throw 'An owned resident login task still points to the prior executable.'
                }
            }
        }
    }
    Update-VerifiedInteractivePins
    if (@(Get-CimInstance Win32_Process -Filter "Name='mtt-file-manager.exe'" |
        Where-Object { $_.ExecutablePath -ieq $legacyApp }).Count) {
        throw 'Legacy product started during shortcut migration; old files were not removed.'
    }
    # Only installed package paths, never arbitrary directories or recursive
    # removal. The exact legacy AppId registration was verified before copy.
    # A user-created file in either product directory is preserved.
    $files = @(
        'mtt-file-manager.exe','mtt-search-service.exe','pdfium.dll',
        'mtt-updater.exe','mtt_explorer_command.dll','mtt-file-manager.identity.msix','unregister_sparse_package.ps1',
        'LICENSE','NOTICE','THIRD_PARTY_NOTICES.md','README.md','VIDEO-RUNTIME.md',
        'search_service_guard.ps1','cleanup_context_menu.ps1','restore_folder_integration.ps1',
        'argus\Argus.exe','argus\Argus-0.10.1-source.zip','argus\Argus-bundle.json',
        'argus\LICENSE.txt','argus\THIRD-PARTY-NOTICES.txt','argus\ARGUS-TAB-CANDIDATE.md'
    )
    # These runtime configuration files may have been customized. Remove an
    # old copy only if the new installation holds identical bytes; otherwise
    # preserve the legacy copy, not silently overwrite either version.
    $runtimeConfig = @(
        'mpv_ui\portable_config\input.conf','mpv_ui\portable_config\mpv.conf',
        'mpv_ui\portable_config\scripts\autoload.lua','mpv_ui\portable_config\scripts\modernH.lua',
        'mpv_ui\portable_config\scripts\vsr.lua','mpv_ui\portable_config\script-opts\osc.conf',
        'mpv_ui\portable_config\fonts\Material-Design-Iconic-Font.ttf'
    )
    # These are exact redistributable license files from the released package.
    $licenses = @(
        'BETTEROFFICE-NOTICE.txt',
        'BetterCopy-MIT.txt',
        'DASHMAP-LICENSE.txt',
        'EGUI-APACHE.txt',
        'EGUI-MIT.txt',
        'FLUENTUI-SYSTEM-ICONS-LICENSE.txt',
        'GPL-2.0.txt',
        'LGPL-2.1.txt',
        'LUCIDE-LICENSE.txt',
        'MATERIAL-DESIGN-ICONIC-FONT-NOTICE.txt',
        'MPV-COPYRIGHT-NOTICE.txt',
        'PCRE2-Unicode.txt',
        'PCRE2.txt',
        'PDFIUM-BINARIES-LICENSE.txt',
        'PDFIUM-LICENSE.txt',
        'PHOSPHOR-LICENSE.txt',
        'PROVENANCE.md',
        'QUICK-XML-LICENSE.txt',
        'README.md',
        'RUSQLITE-LICENSE.txt',
        'SOLAR-ICONS-NOTICE.txt',
        'SOURCE-AVAILABILITY.md',
        'TABLER-ICONS-LICENSE.txt',
        'TINY-SKIA-LICENSE.txt',
        'UNRAR-LICENSE.txt',
        'YRS-LICENSE.txt',
        'ZIP-8-LICENSE.txt',
        'ZLIB-RS-LICENSE.txt',
        'ZSTD-LICENSE.txt',
        'pdfium-win-x64\LICENSE',
        'pdfium-win-x64\VERSION',
        'pdfium-win-x64\args.gn',
        'pdfium-win-x64\licenses\abseil.txt',
        'pdfium-win-x64\licenses\agg23.txt',
        'pdfium-win-x64\licenses\brotli.txt',
        'pdfium-win-x64\licenses\dragonbox-Apache2-LLVM.txt',
        'pdfium-win-x64\licenses\dragonbox-Boost.txt',
        'pdfium-win-x64\licenses\fast_float.txt',
        'pdfium-win-x64\licenses\freetype.txt',
        'pdfium-win-x64\licenses\harfbuzz.txt',
        'pdfium-win-x64\licenses\highway.txt',
        'pdfium-win-x64\licenses\icu.txt',
        'pdfium-win-x64\licenses\lcms.txt',
        'pdfium-win-x64\licenses\libjpeg_turbo.ijg',
        'pdfium-win-x64\licenses\libjpeg_turbo.md',
        'pdfium-win-x64\licenses\libopenjpeg.txt',
        'pdfium-win-x64\licenses\libyuv.txt',
        'pdfium-win-x64\licenses\llvm-libc.txt',
        'pdfium-win-x64\licenses\pdfium.txt',
        'pdfium-win-x64\licenses\rust-library.html',
        'pdfium-win-x64\licenses\simdutf.txt',
        'pdfium-win-x64\licenses\zlib.txt'
    )
    foreach ($file in $files) { Remove-LegacyFile $file }
    foreach ($file in $licenses) { Remove-LegacyFile ('third_party_licenses\'+$file) }
    foreach ($file in $runtimeConfig) {
        $old = Join-Path $legacyRoot $file
        $new = Join-Path $expected $file
        if ((Test-Path -LiteralPath $old -PathType Leaf) -and (Test-Path -LiteralPath $new -PathType Leaf)) {
            if ((Get-FileHash -LiteralPath $old).Hash -eq (Get-FileHash -LiteralPath $new).Hash) {
                Remove-LegacyFile $file
            } else { Write-Host 'Customized legacy runtime configuration preserved in the old directory.' }
        }
    }
    $oldRuntime = Join-Path $legacyRoot 'libmpv-2.dll'
    $newRuntime = Join-Path $expected 'libmpv-2.dll'
    if ((Test-Path -LiteralPath $oldRuntime -PathType Leaf) -and (Test-Path -LiteralPath $newRuntime -PathType Leaf) -and
        (Get-FileHash -LiteralPath $oldRuntime).Hash -eq (Get-FileHash -LiteralPath $newRuntime).Hash) {
        Remove-LegacyFile 'libmpv-2.dll'
    }
    # Remove only the old uninstaller named by prior exact uninstall
    # registration, never wildcard deletion of unrelated unins*.exe.
    Remove-LegacyFile $legacyMigration.Uninstaller
    $stem = [IO.Path]::GetFileNameWithoutExtension($legacyMigration.Uninstaller)
    Remove-LegacyFile ($stem+'.dat')
    Remove-LegacyFile ($stem+'.msg')
    foreach ($dir in @('mpv_ui\portable_config\scripts','mpv_ui\portable_config\fonts','mpv_ui\portable_config\script-opts',
        'mpv_ui\portable_config','mpv_ui','argus','third_party_licenses\pdfium-win-x64\licenses',
        'third_party_licenses\pdfium-win-x64','third_party_licenses','')) {
        $path = if ($dir) { Join-Path $legacyRoot $dir } else { $legacyRoot }
        if ((Test-Path -LiteralPath $path -PathType Container) -and
            @(Get-ChildItem -LiteralPath $path -Force).Count -eq 0) {
            Assert-ProtectedItem (Get-Item -LiteralPath $path -Force)
            [IO.Directory]::Delete($path,$false)
        }
    }
    Remove-ItemProperty -LiteralPath $productKey -Name $migrationMarker -ErrorAction SilentlyContinue
    Remove-ItemProperty -LiteralPath $productKey -Name $migrationRunningMarker -ErrorAction SilentlyContinue
    Write-Host 'Verified legacy product files removed; unknown/user files preserved.'
}

try {
    if ([IO.Path]::GetFullPath($InstallDirectory).TrimEnd('\') -ne $expected) {
        throw 'BD Explorer must use its exact protected Program Files directory.'
    }
    $legacyMigration = Get-LegacyMigration
    Assert-ProtectedTree $expected ($Phase -in @('Start','Validate','FinalizeMigration'))
    if ($legacyMigration) { Assert-ProtectedTree $legacyRoot }
    $existing = Get-VerifiedService
    switch ($Phase) {
        'CloseResident' { exit (Close-ResidentApplication $false) }
        'CloseResidentForce' { exit (Close-ResidentApplication $true) }
        'Validate' {
            if ($legacyMigration) { throw 'Finish the pending legacy directory upgrade before uninstalling.' }
            # Read-only trust/service preflight before invoking the installed
            # resident helper during uninstall. Do not stop or delete anything.
        }
        'Prepare' {
            if (-not $existing) { Assert-FreshCacheFiles }
            Save-LegacyMigration $existing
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
            Copy-LegacyRuntime
            if ($existing) { Stop-VerifiedService }
        }
        'Start' {
            Assert-InstalledHashes
            if (-not $existing) {
                Assert-FreshCacheFiles
                Remove-Item Env:MTT_SEARCH_ALLOW_UNSAFE_SERVICE_INSTALL -ErrorAction SilentlyContinue
                & $exe install
                if ($LASTEXITCODE -ne 0) { throw 'Search service installation failed.' }
            }
            $registered = Get-VerifiedService
            if (-not $registered) { throw 'Search service did not register.' }
            $legacyMoving = $registered.PathName -eq ('"'+$legacyExe+'"')
            try {
                if ($legacyMoving) {
                    if (-not $legacyMigration) { throw 'Unverified legacy service image.' }
                    Stop-VerifiedService
                    $registered = Set-VerifiedServiceImage $registered $exe
                }
                # Rename only the visible service label, preserving its identity/cache.
                $displayName = 'BD Explorer Search Indexer'
                if ($registered.DisplayName -ne $displayName) {
                    & "$env:SystemRoot\System32\sc.exe" config $serviceName displayname= $displayName
                    if ($LASTEXITCODE) { throw 'Search service display name update failed.' }
                    $registered = Get-VerifiedService
                    if (-not $registered -or $registered.DisplayName -ne $displayName) { throw 'Search service display name did not update.' }
                }
                Start-VerifiedService
            } catch {
                # The old payload is still in place. A failed relocation must
                # not strand the user's original service or erase its cache.
                $originalError = $_
                if ($legacyMoving -and (Test-Path -LiteralPath $legacyExe -PathType Leaf)) {
                    try {
                        $current = Get-VerifiedService
                        if ($current -and $current.PathName -eq ('"'+$exe+'"')) {
                            Stop-VerifiedService
                            $null = Set-VerifiedServiceImage $current $legacyExe
                        }
                        if ((Get-OptionalMachineRegistryValue $productKey $migrationRunningMarker) -eq 1) {
                            Start-VerifiedService
                        }
                    } catch { [Console]::Error.WriteLine('Legacy service rollback failed: '+$_.Exception.Message) }
                }
                throw $originalError
            }
        }
        'FinalizeMigration' { Complete-LegacyMigration }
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
    Write-Output "BD Explorer search service guard $Phase succeeded."
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
