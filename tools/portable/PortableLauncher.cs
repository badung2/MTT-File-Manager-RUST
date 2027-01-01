// SPDX-License-Identifier: Apache-2.0
// Windows 11 x64 single-file portable launcher. No installation or network.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32.SafeHandles;

[assembly: AssemblyTitle("BD Explorer Portable")]
[assembly: AssemblyDescription("BD Explorer Portable")]
[assembly: AssemblyProduct("BD Explorer")]

internal static class PortableLauncher
{
    private const string AppName = "BDExplorer.exe";
    private const string ResourceArchive = "mtt.payload.tar.xz";
    private const string ResourceManifest = "mtt.payload.manifest";
    private const string CacheFolder = "MTT-File-Manager-Portable-Admin";
    private const uint ShareRead = 1, ShareWrite = 2, OpenExisting = 3;
    private const uint GenericRead = 0x80000000, ReadAttributes = 0x80;
    private const uint BackupSemantics = 0x02000000, OpenReparsePoint = 0x00200000;

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFile(string path, uint access,
        uint share, IntPtr security, uint disposition, uint flags, IntPtr templateFile);

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeFileInformation
    {
        public uint Attributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME CreationTime, AccessTime, WriteTime;
        public uint VolumeSerialNumber, FileSizeHigh, FileSizeLow, NumberOfLinks, FileIndexHigh, FileIndexLow;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle handle, out NativeFileInformation info);

    private sealed class Entry
    {
        internal readonly string Hash;
        internal readonly long Bytes;
        internal Entry(string hash, long bytes) { Hash = hash; Bytes = bytes; }
    }

    private sealed class Manifest
    {
        internal string ArchiveHash;
        internal long ArchiveBytes;
        internal readonly Dictionary<string, Entry> Files =
            new Dictionary<string, Entry>(StringComparer.OrdinalIgnoreCase);
    }

    private static Stream Resource(string name)
    {
        Stream stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(name);
        if (stream == null) throw new InvalidDataException("Missing embedded resource: " + name);
        return stream;
    }

    private static string Hex(byte[] bytes)
    {
        return BitConverter.ToString(bytes).Replace("-", "").ToLowerInvariant();
    }

    private static string Hash(Stream stream)
    {
        using (SHA256 sha = SHA256.Create()) { return Hex(sha.ComputeHash(stream)); }
    }

    private static bool ValidHash(string hash)
    {
        if (hash.Length != 64) return false;
        foreach (char c in hash)
            if (!(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'f')) return false;
        return true;
    }

    private static string SafeRelative(string path)
    {
        if (String.IsNullOrEmpty(path) || path.Length > 200)
            throw new InvalidDataException("Invalid payload path");
        foreach (string part in path.Split('/'))
        {
            if (part.Length == 0 || part == "." || part == ".." ||
                part.EndsWith(".") || part.EndsWith(" ") || part.StartsWith(" "))
                throw new InvalidDataException("Invalid payload path: " + path);
            foreach (char c in part)
                if (!(c >= '0' && c <= '9') && !(c >= 'A' && c <= 'Z') &&
                    !(c >= 'a' && c <= 'z') && c != '-' && c != '_' && c != '.' && c != ' ')
                    throw new InvalidDataException("Invalid payload character: " + path);
            string stem = part.Split('.')[0].ToUpperInvariant();
            if (stem == "CON" || stem == "PRN" || stem == "AUX" || stem == "NUL" ||
                (stem.Length == 4 && (stem.StartsWith("COM") || stem.StartsWith("LPT")) &&
                 stem[3] >= '0' && stem[3] <= '9'))
                throw new InvalidDataException("Reserved payload path: " + path);
        }
        return path.Replace('/', Path.DirectorySeparatorChar);
    }

    private static Manifest ReadManifest()
    {
        Manifest result = new Manifest();
        using (var reader = new StreamReader(Resource(ResourceManifest), new UTF8Encoding(false, true)))
        {
            string line = reader.ReadLine();
            if (line != "MTT-PORTABLE-V1") throw new InvalidDataException("Invalid manifest version");
            string[] archive = reader.ReadLine().Split('\t');
            result.ArchiveHash = archive[0];
            if (archive.Length != 2 || !ValidHash(archive[0]) ||
                !Int64.TryParse(archive[1], NumberStyles.None, CultureInfo.InvariantCulture,
                    out result.ArchiveBytes) || result.ArchiveBytes <= 0)
                throw new InvalidDataException("Invalid archive hash or size");
            while ((line = reader.ReadLine()) != null)
            {
                string[] fields = line.Split('\t');
                long bytes;
                if (fields.Length != 3 || !ValidHash(fields[0]) ||
                    !Int64.TryParse(fields[1], NumberStyles.None, CultureInfo.InvariantCulture, out bytes))
                    throw new InvalidDataException("Invalid manifest file entry");
                string relative = SafeRelative(fields[2]);
                result.Files.Add(relative, new Entry(fields[0], bytes));
            }
        }
        if (!result.Files.ContainsKey(AppName) || !result.Files.ContainsKey("BDExplorerSearchService.exe") ||
            !result.Files.ContainsKey("LICENSE") ||
            !result.Files.ContainsKey("NOTICE") || !result.Files.ContainsKey("THIRD_PARTY_NOTICES.md"))
            throw new InvalidDataException("Payload lacks required executable or notices");
        return result;
    }

    private static void VerifyDirectory(string path)
    {
        FileAttributes attrs = File.GetAttributes(path);
        if ((attrs & FileAttributes.Directory) == 0 ||
            (attrs & FileAttributes.ReparsePoint) != 0)
            throw new IOException("Unsafe cache directory: " + path);
    }

    // Pin resolved directories and open every payload file without write
    // or delete sharing. These handles survive verification until the app exits.
    private static SafeFileHandle Pin(string path, bool directory)
    {
        SafeFileHandle h = CreateFile(path, directory ? ReadAttributes : GenericRead,
            directory ? ShareRead | ShareWrite : ShareRead,
            IntPtr.Zero, OpenExisting, OpenReparsePoint | (directory ? BackupSemantics : 0), IntPtr.Zero);
        NativeFileInformation info;
        if (h.IsInvalid || !GetFileInformationByHandle(h, out info) ||
            ((info.Attributes & (uint)FileAttributes.ReparsePoint) != 0) ||
            (((info.Attributes & (uint)FileAttributes.Directory) != 0) != directory) ||
            (!directory && info.NumberOfLinks != 1))
        {
            h.Dispose();
            throw new IOException("Unsafe cache object: " + path);
        }
        return h;
    }

    private static DirectorySecurity PrivateAcl()
    {
        var admin = new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null);
        DirectorySecurity acl = new DirectorySecurity();
        acl.SetOwner(admin);
        acl.SetAccessRuleProtection(true, false);
        foreach (SecurityIdentifier sid in new[] {
            admin, new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null) })
        {
            acl.AddAccessRule(new FileSystemAccessRule(sid, FileSystemRights.FullControl,
                InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
                PropagationFlags.None, AccessControlType.Allow));
        }
        // Make the default owner of children unable to change their ACL from
        // a limited token. Enabled administrators still get the grant above.
        acl.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier("S-1-3-4"),
            FileSystemRights.ReadPermissions,
            InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
            PropagationFlags.None, AccessControlType.Allow));
        return acl;
    }

    // Existing root must already be administrator-private. Never change ACLs on an
    // arbitrary pre-existing path, and never delete a corrupt cache tree.
    private static void VerifyPrivateAcl(string path, bool isRoot)
    {
        DirectorySecurity acl = Directory.GetAccessControl(path);
        SecurityIdentifier system = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
        SecurityIdentifier admin = new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null);
        SecurityIdentifier ownerRights = new SecurityIdentifier("S-1-3-4");
        IdentityReference actualOwner = acl.GetOwner(typeof(SecurityIdentifier));
        bool privilegedOwner = admin.Equals(actualOwner) || system.Equals(actualOwner);
        if (isRoot && (!acl.AreAccessRulesProtected || !privilegedOwner))
            throw new IOException("Cache directory is not administrator-owned: " + path);
        bool ownerLimited = false;
        foreach (FileSystemAccessRule rule in acl.GetAccessRules(true, true, typeof(SecurityIdentifier)))
        {
            if (rule.AccessControlType != AccessControlType.Allow) continue;
            if (admin.Equals(rule.IdentityReference) || system.Equals(rule.IdentityReference)) continue;
            // .NET may add Synchronize to an allow ACE.
            if (!ownerRights.Equals(rule.IdentityReference) ||
                (rule.FileSystemRights & ~(FileSystemRights.ReadPermissions | FileSystemRights.Synchronize)) != 0)
                throw new IOException("Unexpected cache access rule: " + path);
            ownerLimited = true;
        }
        if (!privilegedOwner && !ownerLimited)
            throw new IOException("Unrestricted cache owner: " + path);
    }

    private static FileStream TakeLock(string root)
    {
        var deadline = DateTime.UtcNow.AddSeconds(20);
        string path = Path.Combine(root, "publish.lock");
        // OpenOrCreate with OPEN_REPARSE_POINT, no path traversal and no share.
        for (;;)
        {
            SafeFileHandle handle = CreateFile(path, GenericRead | 0x40000000, 0,
                IntPtr.Zero, 4, OpenReparsePoint, IntPtr.Zero);
            NativeFileInformation info;
            if (!handle.IsInvalid)
            {
                if (!GetFileInformationByHandle(handle, out info) ||
                    (info.Attributes & ((uint)FileAttributes.ReparsePoint | (uint)FileAttributes.Directory)) != 0 ||
                    info.NumberOfLinks != 1)
                {
                    handle.Dispose();
                    throw new IOException("Unsafe cache lock");
                }
                return new FileStream(handle, FileAccess.ReadWrite);
            }
            handle.Dispose();
            if (DateTime.UtcNow >= deadline) throw new IOException("Portable cache is busy");
            Thread.Sleep(250);
        }
    }

    private static void AddTree(string root, string directory, Manifest manifest,
        HashSet<string> seen, List<IDisposable> pins)
    {
        pins.Add(Pin(directory, true));
        VerifyPrivateAcl(directory, false);
        foreach (string name in Directory.EnumerateFileSystemEntries(directory))
        {
            FileAttributes attrs = File.GetAttributes(name);
            if ((attrs & FileAttributes.ReparsePoint) != 0)
                throw new IOException("Reparse point rejected: " + name);
            string relative = name.Substring(root.Length + 1);
            if ((attrs & FileAttributes.Directory) != 0)
            {
                // No unexpected directories, including empty ones.
                bool expected = false;
                foreach (string path in manifest.Files.Keys)
                    if (path.StartsWith(relative + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
                    { expected = true; break; }
                if (!expected) throw new InvalidDataException("Unexpected cache directory: " + relative);
                AddTree(root, name, manifest, seen, pins);
                continue;
            }
            Entry entry;
            if (!manifest.Files.TryGetValue(relative, out entry) || !seen.Add(relative))
                throw new InvalidDataException("Unexpected cache file: " + relative);
            var stream = new FileStream(Pin(name, false), FileAccess.Read);
            pins.Add(stream);
            if (stream.Length != entry.Bytes || Hash(stream) != entry.Hash)
                throw new InvalidDataException("Payload checksum mismatch: " + relative);
        }
    }

    private static List<IDisposable> VerifyTree(string root, Manifest manifest)
    {
        var pins = new List<IDisposable>();
        try
        {
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            AddTree(root, root, manifest, seen, pins);
            if (seen.Count != manifest.Files.Count)
                throw new InvalidDataException("Payload file(s) missing");
            return pins;
        }
        catch { Release(pins); throw; }
    }

    private static void Release(List<IDisposable> items)
    {
        for (int i = items.Count - 1; i >= 0; --i) items[i].Dispose();
    }

    // Exact Windows argv quoting, including trailing backslashes.
    private static string Quote(string value)
    {
        var result = new StringBuilder("\"");
        int slashes = 0;
        foreach (char c in value)
        {
            if (c == '\\') { ++slashes; continue; }
            if (c == '"') result.Append('\\', slashes * 2 + 1);
            else result.Append('\\', slashes);
            result.Append(c);
            slashes = 0;
        }
        return result.Append('\\', slashes * 2).Append('"').ToString();
    }

    private static void Extract(string root, string target, Manifest manifest)
    {
        string stage = Path.Combine(root, ".stage-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(stage, PrivateAcl());
        string archive = Path.Combine(stage, "payload.tar.xz");
        string extracted = Path.Combine(stage, "contents");
        Directory.CreateDirectory(extracted);
        using (Pin(stage, true))
        {
            using (Stream payload = Resource(ResourceArchive))
            using (var output = new FileStream(archive, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                payload.CopyTo(output);
                output.Flush(true);
            }

            // Both expected path and expected bytes are part of this EXE.
            // Tar reads only the pinned authenticated archive, not user input.
            using (var input = new FileStream(Pin(archive, false), FileAccess.Read))
            {
                if (input.Length != manifest.ArchiveBytes || Hash(input) != manifest.ArchiveHash)
                    throw new InvalidDataException("Embedded XZ archive checksum mismatch");
                input.Position = 0;
                byte[] magic = { 0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00 };
                foreach (byte b in magic) if (input.ReadByte() != b) throw new InvalidDataException("Not XZ");
                string tar = Path.Combine(Environment.SystemDirectory, "tar.exe");
                var start = new ProcessStartInfo(tar, "-xf " + Quote(archive) + " -C " + Quote(extracted));
                start.UseShellExecute = false;
                start.CreateNoWindow = true;
                start.WorkingDirectory = Environment.SystemDirectory;
                using (Process child = Process.Start(start))
                {
                    if (child == null) throw new IOException("Could not open Windows tar");
                    if (!child.WaitForExit(180000))
                    {
                        child.Kill();
                        throw new IOException("XZ extraction timed out");
                    }
                    if (child.ExitCode != 0) throw new IOException("XZ extraction failed: " + child.ExitCode);
                }
            }
            Release(VerifyTree(extracted, manifest));
            // Never execute from stage. Publish an already verified full tree.
            Directory.Move(extracted, target);
            File.Delete(archive);
        }
        // Only remove the exact, now empty staging directory.
        Directory.Delete(stage);
    }

    [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
    private class ShellLink { }

    // Native IShellLinkW vtable order. Only the setters below are called.
    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown),
     Guid("000214F9-0000-0000-C000-000000000046")]
    private interface IShellLinkW
    {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int chars, IntPtr findData, uint flags);
        void GetIDList(out IntPtr item);
        void SetIDList(IntPtr item);
        void GetDescription(IntPtr value, int chars);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string value);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder directory, int chars);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string directory);
        void GetArguments(IntPtr args, int chars);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string args);
        void GetHotkey(out short hotkey);
        void SetHotkey(short hotkey);
        void GetShowCmd(out int command);
        void SetShowCmd(int command);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int chars, out int index);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string path, int index);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string path, uint flags);
        void Resolve(IntPtr owner, uint flags);
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string path);
    }

    private static void VerifyExplorerShortcut(string file, string launcher, string directory, string explorer)
    {
        IShellLinkW saved = (IShellLinkW)new ShellLink();
        try
        {
            ((System.Runtime.InteropServices.ComTypes.IPersistFile)saved).Load(file, 0); // STGM_READ
            var path = new StringBuilder(32768);
            var working = new StringBuilder(32768);
            var icon = new StringBuilder(32768);
            int index;
            saved.GetPath(path, path.Capacity, IntPtr.Zero, 4); // SLGP_RAWPATH
            saved.GetWorkingDirectory(working, working.Capacity);
            saved.GetIconLocation(icon, icon.Capacity, out index);
            if (!SamePath(path.ToString(), launcher) || !SamePath(working.ToString(), directory) ||
                !SamePath(icon.ToString(), explorer) || index != 0)
                throw new IOException("Saved shortcut paths or icon did not match. Target: " + path +
                    "; working directory: " + working + "; icon: " + icon + "," + index);
        }
        finally { Marshal.FinalReleaseComObject(saved); }
    }

    private static bool SamePath(string actual, string expected)
    {
        return String.Equals(Environment.ExpandEnvironmentVariables(actual),
            expected, StringComparison.OrdinalIgnoreCase);
    }

    // Opt-in only. The link launches this verified portable entry point, not
    // the cached app, and asks Windows for its own Explorer icon at display time.
    private static void CreateExplorerShortcut()
    {
        string launcher = Assembly.GetExecutingAssembly().Location;
        string directory = Path.GetDirectoryName(launcher);
        string explorer = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe");
        if (!File.Exists(explorer)) throw new IOException("Windows Explorer icon source not found.");
        string destination = Path.ChangeExtension(launcher, ".lnk");
        string temporary = Path.Combine(directory, ".mtt-" + Guid.NewGuid().ToString("N") + ".lnk");
        try
        {
            IShellLinkW link = (IShellLinkW)new ShellLink();
            try
            {
                link.SetPath(launcher);
                link.SetWorkingDirectory(directory);
                link.SetDescription("BD Explorer (Portable)");
                link.SetIconLocation(explorer, 0);
                ((System.Runtime.InteropServices.ComTypes.IPersistFile)link).Save(temporary, false);
            }
            finally { Marshal.FinalReleaseComObject(link); }
            VerifyExplorerShortcut(temporary, launcher, directory, explorer);
            File.Move(temporary, destination); // Same-directory publish, never overwrite.
        }
        finally
        {
            if (File.Exists(temporary)) File.Delete(temporary);
        }
    }

    [STAThread]
    private static int Main(string[] args)
    {
        bool verifyOnly = args.Length == 1 && args[0] == "--portable-verify-only";
        bool createShortcut = args.Length == 1 && args[0] == "--create-shortcut";
        string root = "";
        try
        {
            if (createShortcut)
            {
                CreateExplorerShortcut();
                return 0;
            }

            Manifest manifest = ReadManifest();
            string programData = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
            if (String.IsNullOrEmpty(programData)) throw new IOException("Missing ProgramData");
            root = Path.Combine(programData, CacheFolder);
            string target = Path.Combine(root, "app-" + manifest.ArchiveHash);
            List<IDisposable> pins = null;
            // This executable is already elevated by its application manifest.
            // Only administrator-writable files and directories may participate.
            using (Pin(programData, true))
            {
                if (!Directory.Exists(root)) Directory.CreateDirectory(root, PrivateAcl());
                VerifyDirectory(root);
                using (Pin(root, true))
                {
                    VerifyPrivateAcl(root, true);
                    using (TakeLock(root))
                    {
                        if (!Directory.Exists(target)) Extract(root, target, manifest);
                        pins = VerifyTree(target, manifest);
                    }
                    try
                    {
                        if (verifyOnly) return 0;
                        // Release PE imports these three Microsoft x64 C++ runtime DLLs.
                        // They are prerequisites on a clean Windows installation,
                        // not redistributed silently in the portable package.
                        foreach (string runtime in new[] {
                            "MSVCP140.dll", "VCRUNTIME140.dll", "VCRUNTIME140_1.dll" })
                            if (!File.Exists(Path.Combine(Environment.SystemDirectory, runtime)))
                                throw new IOException("Required Microsoft Visual C++ x64 Runtime missing: " + runtime +
                                    "\r\nOfficial redistributable: https://aka.ms/vc14/vc_redist.x64.exe");
                        var arguments = new StringBuilder();
                        foreach (string arg in args)
                        {
                            if (arguments.Length != 0) arguments.Append(' ');
                            arguments.Append(Quote(arg));
                        }
                        var start = new ProcessStartInfo(Path.Combine(target, AppName), arguments.ToString());
                        start.UseShellExecute = false;
                        start.WorkingDirectory = target;
                        using (Process app = Process.Start(start))
                        {
                            if (app == null) throw new IOException("Could not start BD Explorer");
                            app.WaitForExit();
                            return app.ExitCode;
                        }
                    }
                    finally { if (pins != null) Release(pins); }
                }
            }
        }
        catch (Exception ex)
        {
            // Non-interactive verifier returns a nonzero code on any failure.
            if (createShortcut && Console.IsErrorRedirected)
                Console.Error.WriteLine(ex.ToString());
            else if (createShortcut)
                MessageBox.Show("Could not create the BD Explorer shortcut.\r\n" + ex.Message,
                    "BD Explorer Portable", MessageBoxButtons.OK, MessageBoxIcon.Error);
            else if (verifyOnly)
                Console.Error.WriteLine(ex.Message);
            else
                MessageBox.Show("Portable BD Explorer could not be started.\r\n" + ex.Message +
                    "\r\nCache: " + root + "\r\nAny damaged cache has not been overwritten.",
                    "BD Explorer Portable", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
