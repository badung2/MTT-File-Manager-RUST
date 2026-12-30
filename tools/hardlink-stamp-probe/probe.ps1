$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.ComponentModel;
using Microsoft.Win32.SafeHandles;

public static class StampProbe {
    [StructLayout(LayoutKind.Sequential)] struct Basic {
        public long Created, Accessed, Written, Changed;
        public uint Attributes;
    }
    [StructLayout(LayoutKind.Sequential)] struct Id {
        public ulong Volume, Low, High;
    }
    [StructLayout(LayoutKind.Sequential)] struct Descriptor {
        public uint Size;
        public int Type;
        public ulong Low, High;
    }
    [StructLayout(LayoutKind.Sequential)] struct HandleInfo {
        public uint Attr, C0,C1,A0,A1,W0,W1,Volume,SizeHi,SizeLo,Links,IdHi,IdLo;
    }
    [StructLayout(LayoutKind.Sequential)] struct Snapshot {
        public Basic B;
        public Id I;
        public HandleInfo H;
        public bool Same(Snapshot v) {
            return B.Created==v.B.Created && B.Written==v.B.Written && B.Changed==v.B.Changed &&
            B.Attributes==v.B.Attributes && I.Volume==v.I.Volume && I.Low==v.I.Low && I.High==v.I.High &&
            H.SizeHi==v.H.SizeHi && H.SizeLo==v.H.SizeLo && H.Links==v.H.Links;
        }
    }
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern SafeFileHandle CreateFileW(string path,uint access,uint share,IntPtr sa,uint disposition,uint flags,IntPtr template);
    [DllImport("kernel32.dll",SetLastError=true)]
    static extern SafeFileHandle OpenFileById(SafeFileHandle hint,ref Descriptor id,uint access,uint share,IntPtr sa,uint flags);
    [DllImport("kernel32.dll",SetLastError=true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool GetFileInformationByHandleEx(SafeFileHandle h,int cls,out Basic info,uint length);
    [DllImport("kernel32.dll",SetLastError=true,EntryPoint="GetFileInformationByHandleEx")]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool GetId(SafeFileHandle h,int cls,out Id info,uint length);
    [DllImport("kernel32.dll",SetLastError=true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool GetFileInformationByHandle(SafeFileHandle h,out HandleInfo info);
    [DllImport("kernel32.dll",SetLastError=true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool SetFileInformationByHandle(SafeFileHandle h,int cls,ref byte disposition,uint length);
    [DllImport("kernel32.dll",SetLastError=true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool SetFileTime(SafeFileHandle h,IntPtr created,IntPtr accessed,ref long written);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool CreateHardLinkW(string newName,string existing,IntPtr sa);

    const uint ReadAttr=0x80, WriteAttr=0x100, Delete=0x10000, ReadData=1;
    const uint ShareRead=1, ShareDelete=4, OpenExisting=3, Reparse=0x00200000, Backup=0x02000000;
    static SafeFileHandle Open(string p,uint access=Delete|ReadAttr,uint share=ShareRead) {
        var h=CreateFileW(p,access,share,IntPtr.Zero,OpenExisting,Reparse|Backup,IntPtr.Zero);
        if(h.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
        return h;
    }
    static void Check(bool ok) {
        if(!ok) throw new Win32Exception(Marshal.GetLastWin32Error());
    }
    static Snapshot Snap(SafeFileHandle h) {
        Snapshot s=new Snapshot();
        Check(GetFileInformationByHandleEx(h,0,out s.B,(uint)Marshal.SizeOf(typeof(Basic))));
        Check(GetId(h,18,out s.I,(uint)Marshal.SizeOf(typeof(Id))));
        Check(GetFileInformationByHandle(h,out s.H));
        return s;
    }
    static Snapshot PathSnap(string p) { using(var h=Open(p)) return Snap(h); }
    public static void Run(string root,int trials) {
        int same=0, changed=0, errors=0, linkMismatch=0;
        for(int k=0;k<trials;k++) {
            string dir=Path.Combine(root,k.ToString());
            Directory.CreateDirectory(dir);
            string a=Path.Combine(dir,"file.tmp"), b=Path.Combine(dir,"linked.tmp");
            try {
                File.WriteAllBytes(a,new byte[]{100,97,116,97});
                Check(CreateHardLinkW(b,a,IntPtr.Zero));
                Snapshot review=PathSnap(b), before=default(Snapshot), after=default(Snapshot);
                using(var h=Open(a)) {
                    before=Snap(h);
                    Descriptor desc=new Descriptor {Size=(uint)Marshal.SizeOf(typeof(Descriptor)),Type=2,Low=before.I.Low,High=before.I.High};
                    using(var observer=OpenFileById(h,ref desc,ReadAttr|ReadData,ShareRead|ShareDelete,IntPtr.Zero,Reparse)) {
                        if(observer.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
                        byte flag=1;
                        Check(SetFileInformationByHandle(h,4,ref flag,1));
                        h.Dispose();
                        after=Snap(observer);
                    }
                }
                Snapshot remaining=PathSnap(b);
                if(!review.Same(before) || !after.Same(remaining) || after.H.Links!=before.H.Links-1 ||
                    after.B.Written!=before.B.Written || after.B.Created!=before.B.Created ||
                    after.B.Attributes!=before.B.Attributes || after.H.SizeLo!=before.H.SizeLo) {
                    linkMismatch++;
                    continue;
                }
                long modified=remaining.B.Written;
                File.WriteAllBytes(b,new byte[]{101,100,105,116});
                using(var h=Open(b,WriteAttr,ShareRead|ShareDelete)) Check(SetFileTime(h,IntPtr.Zero,IntPtr.Zero,ref modified));
                Snapshot edited=PathSnap(b);
                bool missed=edited.Same(remaining);
                if(missed) same++; else changed++;
                if(k<10 || (missed && same<=10)) {
                    Console.WriteLine("trial={0} reviewChange={1} unlinkChange={2} editChange={3} delta100ns={4} sameStamp={5} links={6}->{7}",k,review.B.Changed,remaining.B.Changed,edited.B.Changed,edited.B.Changed-remaining.B.Changed,missed,review.H.Links,remaining.H.Links);
                }
            } catch(Win32Exception e) {
                if(errors++<10) Console.WriteLine("error trial={0} code={1} {2}",k,e.NativeErrorCode,e.Message);
            } catch(IOException e) {
                if(errors++<10) Console.WriteLine("error trial={0} {1}",k,e.Message);
            } finally {
                Directory.Delete(dir,true);
            }
        }
        Console.WriteLine("summary trials={0} sameStamp={1} changedStamp={2} observerMismatch={3} errors={4}",trials,same,changed,linkMismatch,errors);
        if(same+changed==0) throw new Exception("No valid trials");
    }
}
'@
$root = Join-Path $env:RUNNER_TEMP ('mtt-ntfs-stamp-probe-' + [guid]::NewGuid())
New-Item -ItemType Directory $root | Out-Null
try {
  Write-Host "OS $([Environment]::OSVersion.Version), volume $((Get-Volume -DriveLetter $root.Substring(0,1)).FileSystem)"
  [StampProbe]::Run($root, 1500)
} finally {
  Remove-Item $root -Recurse -Force
}
