param(
    [Parameter(Mandatory=$true)][string]$Candidate,
    [switch]$ExpectElevated,
    [switch]$ExplorerTransfer
)
# Uses only disposable runner input, fixtures and GUID-scoped user registry entries.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true') {
    throw 'Run this synthetic desktop test on a disposable GitHub Actions runner.'
}
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing, System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
public static class LocalSearchCapture {
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect {
        public int Left, Top, Right, Bottom;
        public int Width { get { return Right-Left; } }
        public int Height { get { return Bottom-Top; } }
        public bool IsEmpty { get { return Width<=0 || Height<=0; } }
    }
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr dc, uint flags);
    [DllImport("user32.dll")] private static extern bool ScreenToClient(IntPtr hwnd, ref Point point);
    [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("dwmapi.dll")] public static extern int DwmFlush();
    public static bool PostAppMove(IntPtr hwnd, int clientX, int clientY) {
        return PostMessage(hwnd,0x0200,IntPtr.Zero,new IntPtr((clientY << 16) | (clientX & 0xffff)));
    }

    public static bool PostAppClick(IntPtr hwnd, int x, int y) {
        var pt = new Point { X=x, Y=y };
        if (!ScreenToClient(hwnd,ref pt) || pt.X < 0 || pt.Y < 0) return false;
        var lp = new IntPtr((pt.Y << 16) | (pt.X & 0xffff));
        return PostMessage(hwnd, 0x0200, IntPtr.Zero, lp) &&
            PostMessage(hwnd, 0x0201, new IntPtr(1), lp) &&
            PostMessage(hwnd, 0x0202, IntPtr.Zero, lp);
    }
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hwnd, int command);
    [StructLayout(LayoutKind.Sequential)]
    public struct Point { public int X, Y; }
    private delegate bool EnumWindowCallback(IntPtr hwnd, IntPtr data);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowCallback callback, IntPtr data);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr hwnd, int attribute, out uint value, int size);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int size);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(Point pos);
    [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int w, int h, uint flags);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out Point pos);
    public static string Title(IntPtr hwnd) {
        var title = new StringBuilder(512);
        GetWindowText(hwnd,title,title.Capacity);
        return title.ToString();
    }
    public static bool Cloaked(IntPtr hwnd) {
        uint state;
        return DwmGetWindowAttribute(hwnd, 14, out state, 4) == 0 && state != 0;
    }
    public static IntPtr FindVisibleMainWindow(uint target) {
        var result = IntPtr.Zero;
        EnumWindows((hwnd, _) => {
            uint pid;
            GetWindowThreadProcessId(hwnd, out pid);
            if (pid != target || !IsWindowVisible(hwnd) || Cloaked(hwnd) || !(Title(hwnd).Contains("BD Explorer") || Title(hwnd).Contains("MTT File Manager")))
                return true;
            result = hwnd;
            return false;
        }, IntPtr.Zero);
        return result;
    }
    public static bool ForegroundByClick(IntPtr hwnd, int x, int y) {
        // Only this disposable runner. Put the verified test app above the
        // runner console, then let an ordinary click give it keyboard focus.
        SetWindowPos(hwnd, new IntPtr(-1), 0, 0, 0, 0, 0x0013);
        Thread.Sleep(700);
        var hit = GetAncestor(WindowFromPoint(new Point { X=x, Y=y }), 2);
        if (hit != hwnd) {
            Console.WriteLine("Focus point {0},{1}: foreground=\"{2}\", hit=\"{3}\", target cloaked={4}", x, y, Title(GetForegroundWindow()), Title(hit), Cloaked(hwnd));
            return false;
        }
        SetCursorPos(x,y);
        mouse_event(0x0002,0,0,0,UIntPtr.Zero);
        mouse_event(0x0004,0,0,0,UIntPtr.Zero);
        return true;
    }
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] private static extern int GetClassName(IntPtr hwnd,StringBuilder name,int size);
    [DllImport("shell32.dll")] public static extern void SHChangeNotify(uint eventId,uint flags,IntPtr a,IntPtr b);
    [DllImport("advapi32.dll",SetLastError=true)] private static extern bool OpenProcessToken(IntPtr process,uint access,out IntPtr token);
    [DllImport("advapi32.dll",SetLastError=true)] private static extern bool GetTokenInformation(IntPtr token,int kind,out uint value,uint bytes,out uint returned);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
    [DllImport("advapi32.dll",EntryPoint="GetTokenInformation",SetLastError=true)] private static extern bool GetTokenInformationBuffer(IntPtr token,int kind,IntPtr data,uint bytes,out uint returned);
    [DllImport("advapi32.dll")] private static extern IntPtr GetSidSubAuthorityCount(IntPtr sid);
    [DllImport("advapi32.dll")] private static extern IntPtr GetSidSubAuthority(IntPtr sid,uint index);
    public static uint IntegrityRid(IntPtr process) {
        IntPtr token;
        if(!OpenProcessToken(process,8,out token)) throw new System.ComponentModel.Win32Exception();
        try {
            uint n;
            GetTokenInformationBuffer(token,25,IntPtr.Zero,0,out n);
            if(n==0) throw new System.ComponentModel.Win32Exception();
            IntPtr buffer=Marshal.AllocHGlobal((int)n);
            try {
                if(!GetTokenInformationBuffer(token,25,buffer,n,out n)) throw new System.ComponentModel.Win32Exception();
                IntPtr sid=Marshal.ReadIntPtr(buffer);
                byte count=Marshal.ReadByte(GetSidSubAuthorityCount(sid));
                if(count==0) throw new InvalidOperationException("Empty integrity SID");
                return unchecked((uint)Marshal.ReadInt32(GetSidSubAuthority(sid,(uint)count-1)));
            } finally { Marshal.FreeHGlobal(buffer); }
        } finally { CloseHandle(token); }
    }
    public static uint ProcessId(IntPtr hwnd) {
        uint pid; GetWindowThreadProcessId(hwnd,out pid); return pid;
    }
    public static bool RemoveTopmost(IntPtr hwnd) {
        return SetWindowPos(hwnd,new IntPtr(-2),0,0,0,0,0x0013);
    }
    public static IntPtr FindExplorerFixture(string uniqueFolderName) {
        IntPtr found=IntPtr.Zero;
        EnumWindows((hwnd, data) => {
            if(!IsWindowVisible(hwnd) || Cloaked(hwnd)) return true;
            var name=new StringBuilder(64);
            GetClassName(hwnd,name,name.Capacity);
            if(name.ToString()!="CabinetWClass" && name.ToString()!="ExploreWClass") return true;
            if(Title(hwnd).IndexOf(uniqueFolderName,StringComparison.OrdinalIgnoreCase)<0) return true;
            uint pid;
            GetWindowThreadProcessId(hwnd,out pid);
            using(var process=System.Diagnostics.Process.GetProcessById((int)pid)) {
                if(!String.Equals(process.ProcessName,"explorer",StringComparison.OrdinalIgnoreCase)) return true;
            }
            found=hwnd; return false;
        },IntPtr.Zero);
        return found;
    }
    public static bool CloseFixtureExplorer(IntPtr hwnd,string uniqueFolderName) {
        if(FindExplorerFixture(uniqueFolderName)!=hwnd) return false;
        return PostMessage(hwnd,0x0010,IntPtr.Zero,IntPtr.Zero);
    }
    public static bool Elevated(IntPtr process) {
        IntPtr token;
        if(!OpenProcessToken(process,8,out token)) throw new System.ComponentModel.Win32Exception();
        try {
            uint value, n;
            if(!GetTokenInformation(token,20,out value,4,out n)) throw new System.ComponentModel.Win32Exception();
            return value!=0;
        } finally { CloseHandle(token); }
    }
    // The stock #32768 menu window may not expose UI Automation descendants,
    // in particular across the hosted runner's elevated desktop. Read the
    // visible Win32 menu itself via documented User32 APIs instead.
    [StructLayout(LayoutKind.Sequential)]
    private struct MenuBarInfo {
        public uint cbSize;
        public Rect rcBar;
        public IntPtr hMenu, hwndMenu;
        public uint flags;
    }
    [DllImport("user32.dll",SetLastError=true)] private static extern bool GetMenuBarInfo(IntPtr hwnd,int objId,int item,ref MenuBarInfo info);
    [DllImport("user32.dll",SetLastError=true)] private static extern int GetMenuItemCount(IntPtr menu);
    [DllImport("user32.dll",CharSet=CharSet.Unicode,EntryPoint="GetMenuStringW",SetLastError=true)]
    private static extern int GetMenuString(IntPtr menu,uint item,StringBuilder text,int chars,uint flags);
    [DllImport("user32.dll",SetLastError=true)] private static extern uint GetMenuState(IntPtr menu,uint item,uint flags);
    [DllImport("user32.dll",SetLastError=true)] private static extern bool GetMenuItemRect(IntPtr hwnd,IntPtr menu,uint item,out Rect rect);
    public class NativeMenuItem {
        public string Name { get; set; }
        public bool IsEnabled { get; set; }
        public Rect BoundingRectangle { get; set; }
        // Keep the existing menu action/capture code compatible with UIA.
        public NativeMenuItem Current { get { return this; } }
    }
    public static NativeMenuItem[] VisibleMenuItems(IntPtr popup) {
        const int OBJID_CLIENT=-4;
        const uint MF_BYPOSITION=0x400;
        var info=new MenuBarInfo();
        info.cbSize=(uint)Marshal.SizeOf(typeof(MenuBarInfo));
        if (!GetMenuBarInfo(popup,OBJID_CLIENT,0,ref info) || info.hMenu==IntPtr.Zero)
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(),"GetMenuBarInfo popup");
        int count=GetMenuItemCount(info.hMenu);
        if(count<0) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(),"GetMenuItemCount");
        Console.WriteLine("Actual popup HMENU=0x{0:X} Win32 count={1}",info.hMenu.ToInt64(),count);
        var results=new System.Collections.Generic.List<NativeMenuItem>();
        for(uint position=0;position<count;position++) {
            var text=new StringBuilder(2048);
            GetMenuString(info.hMenu,position,text,text.Capacity,MF_BYPOSITION);
            uint state=GetMenuState(info.hMenu,position,MF_BYPOSITION);
            Rect itemRect;
            if(!GetMenuItemRect(IntPtr.Zero,info.hMenu,position,out itemRect) || itemRect.IsEmpty) {
                var itemInfo=new MenuBarInfo();
                itemInfo.cbSize=info.cbSize;
                if(!GetMenuBarInfo(popup,OBJID_CLIENT,(int)position+1,ref itemInfo)) {
                    Console.WriteLine("Menu item {0} no rect (text='{1}', state=0x{2:X})",position,text,state);
                    continue;
                }
                itemRect=itemInfo.rcBar;
            }
            if (text.Length==0 || itemRect.IsEmpty) continue;
            results.Add(new NativeMenuItem {
                Name=text.ToString(),
                IsEnabled=state!=uint.MaxValue && (state&3)==0,
                BoundingRectangle=itemRect
            });
        }
        return results.ToArray();
    }
    public static IntPtr FindPopup(uint target) {
        IntPtr found=IntPtr.Zero;
        EnumWindows((hwnd, data) => {
            if(!IsWindowVisible(hwnd)) return true;
            uint pid;
            GetWindowThreadProcessId(hwnd,out pid);
            if(pid!=target) return true;
            var name=new StringBuilder(64);
            GetClassName(hwnd,name,name.Capacity);
            if(name.ToString()!="#32768") return true;
            found=hwnd;
            return false;
        },IntPtr.Zero);
        return found;
    }
    public static bool OwnPoint(IntPtr hwnd, int x, int y) {
        return GetAncestor(WindowFromPoint(new Point { X=x,Y=y }), 2)==hwnd;
    }
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, int data, UIntPtr extra);
}
'@
$null = [LocalSearchCapture]::SetThreadDpiAwarenessContext([IntPtr](-4))
$os = Get-CimInstance Win32_OperatingSystem
if ($os.Caption -notlike '*Windows*') { throw 'Capture must use a Windows desktop runner.' }
Write-Host "$($os.Caption) build $($os.BuildNumber)"




$rootApp = @(Get-ChildItem -LiteralPath $Candidate -Recurse -Filter 'mtt-file-manager.exe' -File)
if ($rootApp.Count -ne 1) { throw 'Expected exactly one built MTT app.' }
$exe=$rootApp[0].FullName
Write-Host ("App SHA256: " + (Get-FileHash -LiteralPath $exe).Hash)
$localAppData=[Environment]::GetFolderPath('LocalApplicationData')
$state=Join-Path $localAppData 'MTT-File-Manager\state\app_state.db'
if (Test-Path $state) { throw 'Expected blank runner profile.' }
$uid=[Guid]::NewGuid().ToString('N')
$fixture=New-Item -ItemType Directory -Path (Join-Path $localAppData "MTT-Shell-Proof-$uid")
$child=New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'Folder')
$alpha=Join-Path $fixture.FullName 'Alpha.txt'
$bravo=Join-Path $fixture.FullName 'Bravo.txt'
$extension=".mttsmoke$uid"
$probeName="NativeVerb$extension"
$probe=Join-Path $fixture.FullName $probeName
$outer=Join-Path $fixture.FullName 'ShellSearchOuter.txt'
$inner=Join-Path $child.FullName 'ShellSearchInner.txt'
foreach ($path in @($alpha,$bravo,$probe,$outer,$inner)) {
    [IO.File]::WriteAllText($path,'Synthetic Shell proof')
}
$out=New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE 'native-shell-proof') -Force
$marker=Join-Path $fixture.FullName 'verb-marker'
$commandScript=Join-Path $fixture.FullName 'verb-handler.ps1'
@'
param([string]$File)
[IO.File]::WriteAllText((Join-Path $PSScriptRoot 'verb-marker'), $File)
'@ | Set-Content -LiteralPath $commandScript -Encoding Unicode
$progId="MTT.NativePopupSmoke.$uid"
$classes='HKCU:\Software\Classes'
$extKey=Join-Path $classes $extension
$progKey=Join-Path $classes $progId
$verbLabel='MTT disposable native Shell verb proof'
$env:MTT_FIXTURE_STATE=$state
@'
import json,os,sqlite3
from pathlib import Path
p=Path(os.environ["MTT_FIXTURE_STATE"])
p.parent.mkdir(parents=True,exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute("CREATE TABLE user_preferences (key TEXT PRIMARY KEY,value TEXT)")
    db.executemany("INSERT INTO user_preferences VALUES (?,?)", [
        ("language","ko-KR"),("theme_mode","light"),("view_mode","grid"),
        ("interface_scale","1"),("list_stripes_enabled","false"),("show_preview_panel","false"),
        ("hover_preview","false"),("dual_panel_enabled","false"),("minimize_to_tray","false"),
        ("window_is_maximized","false"),("window_width","1100"),("window_height","700"),
    ])
'@ | python -
if ($LASTEXITCODE) { throw 'Failed to seed fixture profile.' }
$ws=New-Object -ComObject WScript.Shell

function Find-Element {
    param($Root,[string]$Name)
    $condition = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::NameProperty,$Name
    )
    $Root.FindFirst([Windows.Automation.TreeScope]::Descendants,$condition)
}

function Click-Element {
    param($Element,[IntPtr]$Handle)
    $invoke = $null
    if ($Element.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern,[ref]$invoke)) {
        $invoke.Invoke()
        return
    }
    $bounds = $Element.Current.BoundingRectangle
    if ($bounds.IsEmpty -or $Element.Current.IsOffscreen) { throw 'UI element is not visible.' }
    $px = [int]($bounds.Left+$bounds.Width/2)
    $py = [int]($bounds.Top+$bounds.Height/2)
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) {
        if (-not [LocalSearchCapture]::PostAppClick($Handle,$px,$py)) { throw 'Could not click verified app control.' }
    } else {
        $null = [LocalSearchCapture]::SetCursorPos($px,$py)
        [LocalSearchCapture]::mouse_event(0x0002,0,0,0,[UIntPtr]::Zero)
        [LocalSearchCapture]::mouse_event(0x0004,0,0,0,[UIntPtr]::Zero)
    }
}


function Wait-Visible {
    param([IntPtr]$Handle,[string]$Label,[int]$Seconds=20)
    $until = [DateTime]::UtcNow.AddSeconds($Seconds)
    do {
        $root = [Windows.Automation.AutomationElement]::FromHandle($Handle)
        $condition = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$Label)
        $element = $root.FindAll([Windows.Automation.TreeScope]::Descendants,$condition) | Where-Object { -not $_.Current.IsOffscreen -and -not $_.Current.BoundingRectangle.IsEmpty } | Select-Object -First 1
        if ($element -and -not $element.Current.IsOffscreen) { return $element }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::UtcNow -lt $until)
    throw "Expected visible UI element '$Label'."
}
function Ensure-Foreground([IntPtr]$Handle,[int]$ProcessId) {
    for ($i=0;$i -lt 5;$i++) {
        if ([LocalSearchCapture]::GetForegroundWindow() -eq $Handle) { return }
        $old = [LocalSearchCapture]::GetForegroundWindow()
        if ([LocalSearchCapture]::Title($old) -eq 'Microsoft account') {
            $null = [LocalSearchCapture]::ShowWindowAsync($old,6)
        }
        $null = $ws.AppActivate($ProcessId)
        $null = [LocalSearchCapture]::SetForegroundWindow($Handle)
        Start-Sleep -Milliseconds 400
    }
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) {
        $target = New-Object LocalSearchCapture+Rect
        if (-not [LocalSearchCapture]::GetWindowRect($Handle,[ref]$target)) { throw 'Missing MTT bounds' }
        $screen = [Windows.Forms.Screen]::FromHandle($Handle).WorkingArea
        $visible = [Drawing.Rectangle]::Intersect($screen,[Drawing.Rectangle]::FromLTRB($target.Left,$target.Top,$target.Right,$target.Bottom))
        $null = [LocalSearchCapture]::ForegroundByClick($Handle,[int]($visible.Left + .65*$visible.Width),[int]($visible.Top + .80*$visible.Height))
    }
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) { throw 'MTT is not in the foreground; keyboard input was not sent.' }
}

function Get-WindowBounds([IntPtr]$Handle) {
    $r=New-Object LocalSearchCapture+Rect
    if (-not [LocalSearchCapture]::GetWindowRect($Handle,[ref]$r)) { throw 'Missing window bounds' }
    return $r
}
function Move-Real([IntPtr]$Handle,[int]$x,[int]$y) {
    $r=Get-WindowBounds $Handle
    $screenX=$r.Left+$x; $screenY=$r.Top+$y
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle -or -not [LocalSearchCapture]::OwnPoint($Handle,$screenX,$screenY)) { throw "Refuse pointer outside verified target at $x,$y" }
    $null=[LocalSearchCapture]::SetCursorPos($screenX,$screenY)
}
function Click-Real([IntPtr]$Handle,[int]$x,[int]$y,[ValidateSet('Ctrl','Shift','None')][string]$Modifier='None') {
    Move-Real $Handle $x $y
    Start-Sleep -Milliseconds 150
    $vk = if ($Modifier -eq 'Ctrl') { 0x11 } elseif ($Modifier -eq 'Shift') { 0x10 } else { 0 }
    if ($vk) {
        [LocalSearchCapture]::keybd_event([byte]$vk,0,0,[UIntPtr]::Zero)
        Start-Sleep -Milliseconds 450
    }
    try {
        if ($vk -and [LocalSearchCapture]::GetAsyncKeyState($vk) -ge 0) { throw "Modifier $Modifier not held before the click." }
        [LocalSearchCapture]::mouse_event(0x0002,0,0,0,[UIntPtr]::Zero)
        Start-Sleep -Milliseconds 110
        [LocalSearchCapture]::mouse_event(0x0004,0,0,0,[UIntPtr]::Zero)
        if ($vk) {
            # Winit can sample modifier state during a later frame. Keep the key
            # down until both pointer events have been processed by the actual app.
            Start-Sleep -Milliseconds 500
            if ([LocalSearchCapture]::GetAsyncKeyState($vk) -ge 0) { throw "Modifier $Modifier unexpectedly released." }
        }
    } finally { if ($vk) { [LocalSearchCapture]::keybd_event([byte]$vk,0,2,[UIntPtr]::Zero) } }
}
function Confirm-FocusedText([IntPtr]$Handle,[string]$Expected) {
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) { throw 'MTT lost focus.' }
    # Clipboard contains synthetic test text only. Empty first so a missing
    # Copy event cannot be mistaken for a successful exact input assertion.
    [Windows.Forms.Clipboard]::Clear()
    [Windows.Forms.SendKeys]::SendWait('^a')
    Start-Sleep -Milliseconds 300
    [Windows.Forms.SendKeys]::SendWait('^c')
    Start-Sleep -Milliseconds 400
    $actual = [Windows.Forms.Clipboard]::GetText()
    [Windows.Forms.SendKeys]::SendWait('{RIGHT}')
    if ($actual -cne $Expected) { throw "Expected exact focused query '$Expected', got '$actual'." }
    Write-Host "Verified exact query text: $Expected"
}
function Input-Search([IntPtr]$Handle, $Mode, [string]$Text) {
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) { throw 'MTT lost focus.' }
    $b = $Mode.Current.BoundingRectangle
    $px = [int]($b.Left - 100)
    $py = [int]($b.Top + $b.Height/2)
    $null = [LocalSearchCapture]::SetCursorPos($px,$py)
    [LocalSearchCapture]::mouse_event(0x0002,0,0,0,[UIntPtr]::Zero)
    [LocalSearchCapture]::mouse_event(0x0004,0,0,0,[UIntPtr]::Zero)
    Start-Sleep -Milliseconds 400
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) { throw 'MTT lost focus.' }
    # Do not issue selection and paste in one WGPU input pass.
    [Windows.Forms.SendKeys]::SendWait('^a')
    Start-Sleep -Milliseconds 400
    [Windows.Forms.Clipboard]::SetText($Text)
    [Windows.Forms.SendKeys]::SendWait('^v')
    Start-Sleep -Milliseconds 500
    Confirm-FocusedText $Handle $Text
}

function Wait-Menu([int]$ProcessId,[int]$Seconds=12) {
    $deadline=[DateTime]::UtcNow.AddSeconds($Seconds)
    do {
        $menu=[LocalSearchCapture]::FindPopup([uint32]$ProcessId)
        if ($menu -ne [IntPtr]::Zero) { Start-Sleep -Milliseconds 250; return $menu }
        Start-Sleep -Milliseconds 150
    } while ([DateTime]::UtcNow -lt $deadline)
    throw 'No actual native Win32 #32768 menu for this MTT process.'
}
function Wait-MenuClosed([int]$ProcessId) {
    $end=[DateTime]::UtcNow.AddSeconds(5)
    do {
        if ([LocalSearchCapture]::FindPopup([uint32]$ProcessId) -eq [IntPtr]::Zero) {
            Start-Sleep -Milliseconds 600
            if ([LocalSearchCapture]::FindPopup([uint32]$ProcessId) -eq [IntPtr]::Zero) { return }
        }
        Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $end)
    throw 'Native menu did not dismiss.'
}
function Menu-Items([IntPtr]$Menu) {
    try {
        $native=@([LocalSearchCapture]::VisibleMenuItems($Menu))
        if ($native.Count -gt 0) {
            return $native
        }
        Write-Warning 'Win32 menu has no string-labeled item rectangles; trying UIA.'
    } catch {
        Write-Warning "Win32 popup read failed: $_"
    }
    $root=[Windows.Automation.AutomationElement]::FromHandle($Menu)
    $root.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition) |
        Where-Object { $_.Current.ControlType -eq [Windows.Automation.ControlType]::MenuItem -and -not $_.Current.IsOffscreen -and -not $_.Current.BoundingRectangle.IsEmpty }
}
function Read-ScreenFrame([IntPtr]$Handle) {
    $r=Get-WindowBounds $Handle
    $screen=[Windows.Forms.Screen]::FromHandle($Handle).Bounds
    $rect=[Drawing.Rectangle]::Intersect($screen,[Drawing.Rectangle]::FromLTRB($r.Left,$r.Top,$r.Right,$r.Bottom))
    if ($rect.Width -le 0 -or $rect.Height -le 0) { throw 'Empty capture rectangle' }
    $bitmap=[Drawing.Bitmap]::new($rect.Width,$rect.Height)
    $g=[Drawing.Graphics]::FromImage($bitmap)
    try {
        $null=[LocalSearchCapture]::DwmFlush()
        $g.CopyFromScreen($rect.Left,$rect.Top,0,0,$rect.Size)
        return [pscustomobject]@{ Rect=$rect; Bitmap=$bitmap }
    } catch {
        $bitmap.Dispose()
        throw
    } finally { $g.Dispose() }
}
function Capture-Rect([IntPtr]$Handle,[string]$Phase) {
    $frame=Read-ScreenFrame $Handle
    try {
        $frame.Bitmap.Save((Join-Path $out.FullName "$Phase.png"),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $frame.Bitmap.Dispose() }
}
function Measure-RowPaint($Before,$After,$Row) {
    # Observe the actual display at the UIA row's absolute screen rectangle.
    # A newly constructed accessibility tree alone does not prove the WGPU
    # popup has appeared: the previous runner captured a blank menu frame.
    $left=[int][Math]::Ceiling([Math]::Max([Math]::Max($Before.Rect.Left,$After.Rect.Left),$Row.Left))
    $top=[int][Math]::Ceiling([Math]::Max([Math]::Max($Before.Rect.Top,$After.Rect.Top),$Row.Top))
    $right=[int][Math]::Floor([Math]::Min([Math]::Min($Before.Rect.Right,$After.Rect.Right),$Row.Right))
    $bottom=[int][Math]::Floor([Math]::Min([Math]::Min($Before.Rect.Bottom,$After.Rect.Bottom),$Row.Bottom))
    $count=0; $changed=0
    for ($y=$top;$y -lt $bottom;$y+=4) {
        for ($x=$left;$x -lt $right;$x+=5) {
            $prev=$Before.Bitmap.GetPixel($x-$Before.Rect.Left,$y-$Before.Rect.Top)
            $now=$After.Bitmap.GetPixel($x-$After.Rect.Left,$y-$After.Rect.Top)
            $delta=[Math]::Abs([int]$prev.R-[int]$now.R)+[Math]::Abs([int]$prev.G-[int]$now.G)+[Math]::Abs([int]$prev.B-[int]$now.B)
            $count++
            if ($delta -ge 21) { $changed++ }
        }
    }
    return ($count -ge 40 -and $changed -ge 12 -and ($changed/[double]$count) -ge .03)
}
function Record-Menu([IntPtr]$Menu,[string]$Phase) {
    # Save actual rendered pixels even if the observation API fails, so the
    # next failure cannot be mistaken for a missing or empty application menu.
    Capture-Rect $Menu $Phase
    $names=@(Menu-Items $Menu | ForEach-Object { $_.Current.Name })
    $names | Set-Content -LiteralPath (Join-Path $out.FullName "$Phase.txt") -Encoding UTF8
    if ($names.Count -eq 0) { throw 'Actual native popup has no readable menu items through Win32 or UIA; see its screenshot.' }
    Write-Host "$Phase real #32768 menu: $($names -join ' | ')"
}
# This disposable Windows runner has a genuine native Quick Access row.
# Do not accept the old separately appended BD Explorer label as a pass.
$pinFavoritePattern='^(Pin to Quick access|즐겨찾기에 고정(?:\([A-Z0-9]\))?|즐겨찾기 추가(?:\([A-Z0-9]\))?)$'
$unpinFavoritePattern='^(Unpin from Quick access|즐겨찾기에서 고정 해제(?:\([A-Z0-9]\))?|즐겨찾기 고정 해제(?:\([A-Z0-9]\))?|즐겨찾기에서 제거(?:\([A-Z0-9]\))?)$'
function Assert-FavoriteMenu([IntPtr]$Menu,[string]$Expected='') {
    $names=@(Menu-Items $Menu | ForEach-Object { $_.Current.Name -replace '&','' })
    $appended=@($names | Where-Object { $_ -match '^(즐겨찾기 추가|즐겨찾기에서 제거) \(BD Explorer\)$' })
    if ($appended.Count -ne 0) {
        throw "Unexpected separately appended favorite command: $($appended -join ' | ')."
    }
    if ($Expected) {
        $expectedPattern=if ($Expected -eq 'pin') { $pinFavoritePattern } else { $unpinFavoritePattern }
        $matching=@(for ($i=0;$i -lt $names.Count;$i++) {
            if ($names[$i] -match $pinFavoritePattern -or $names[$i] -match $unpinFavoritePattern) {
                [pscustomobject]@{Name=$names[$i];Position=$i}
            }
        })
        if ($matching.Count -ne 1 -or $matching[0].Name -notmatch $expectedPattern -or
            $matching[0].Position -ge ($names.Count-1)) {
            throw "Expected one inline '$Expected' favorite; actual rows: $($names -join ' | ')."
        }
        Write-Host "One inline $Expected favorite at native position $($matching[0].Position): $($matching[0].Name)"
        return $matching[0]
    }
    if (@($names | Where-Object { $_ -match '^(즐겨찾기 추가|즐겨찾기에서 제거)(?:\([A-Z0-9]\))?$' }).Count -ne 0) {
        throw 'Ineligible target exposed the BD Explorer inline favorite command.'
    }
}
function Read-SystemQuickAccessVerb {
    # Read the independent Windows Shell object's labels only. Never invoke
    # a Windows favorite verb, and never modify its underlying pinned data.
    try {
        $shell=New-Object -ComObject Shell.Application
        $folder=$shell.NameSpace($fixture.FullName)
        $item=$folder.ParseName('Folder')
        $verbs=@($item.Verbs() | ForEach-Object { $_.Name -replace '&','' })
        $matches=@($verbs | Where-Object { $_ -match $pinFavoritePattern -or $_ -match $unpinFavoritePattern })
        if ($matches.Count -eq 1) { return $matches[0] }
    } catch { Write-Warning "Independent Windows verb read unavailable: $_" }
    return $null
}
function Assert-SystemFavoriteUnchanged([string]$Expected) {
    if (-not $Expected) { return }
    $actual=Read-SystemQuickAccessVerb
    if ($actual -cne $Expected) {
        throw "Windows Quick Access state changed or became unreadable: expected '$Expected', actual '$actual'."
    }
    Write-Host "Independent Windows Shell favorite verb unchanged: $actual"
}
function Assert-FavoriteStored([int]$ExpectedCount) {
    $env:MTT_FAVORITE_PATH=$child.FullName
    $env:MTT_FAVORITE_COUNT=[string]$ExpectedCount
    @'
from pathlib import Path
import os, sqlite3, time
target = os.environ["MTT_FAVORITE_PATH"]
uri = Path(os.environ["MTT_FIXTURE_STATE"]).resolve().as_uri() + "?mode=ro"
count = int(os.environ["MTT_FAVORITE_COUNT"])
expected = [(target, "Folder")] * count
deadline = time.monotonic() + 5
with sqlite3.connect(uri, uri=True) as db:
    while True:
        rows = db.execute("SELECT path, display_name FROM pinned_folders").fetchall()
        if rows == expected:
            break
        assert time.monotonic() < deadline, (rows, target, count)
        time.sleep(0.1)
print(f"Persisted exact BD Explorer favorite count: {count}")
'@ | python '-'
    if ($LASTEXITCODE) { throw 'Persisted folder favorite did not match the action.' }
}
function Menu-Action([IntPtr]$Menu,[string]$Pattern) {
    $item=Menu-Items $Menu | Where-Object { ($_.Current.Name -replace '&','') -match $Pattern -and $_.Current.IsEnabled } | Select-Object -First 1
    if (-not $item) { throw "Native menu lacks enabled command matching '$Pattern'." }
    $b=$item.Current.BoundingRectangle
    $x=[int]($b.Left+$b.Width/2); $y=[int]($b.Top+$b.Height/2)
    if (-not [LocalSearchCapture]::OwnPoint($Menu,$x,$y)) { throw 'Refuse click outside verified native menu.' }
    $null=[LocalSearchCapture]::SetCursorPos($x,$y)
    [LocalSearchCapture]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
    Start-Sleep -Milliseconds 100
    [LocalSearchCapture]::mouse_event(4,0,0,0,[UIntPtr]::Zero)
}
function Item-Point([IntPtr]$Handle,[string]$Name) {
    $element=Wait-Visible $Handle $Name
    $r=Get-WindowBounds $Handle
    $b=$element.Current.BoundingRectangle
    $point=@([int]($b.Left+$b.Width/2-$r.Left),[int]($b.Top+$b.Height/2-$r.Top))
    if ($point[0] -lt 200 -or $point[1] -lt 110) { throw "Item '$Name' is outside the expected grid." }
    return $point
}
function Right-Real([IntPtr]$Handle,[int]$x,[int]$y) {
    Move-Real $Handle $x $y
    Start-Sleep -Milliseconds 250
    if ($script:menuBaseline) { $script:menuBaseline.Bitmap.Dispose() }
    $script:menuBaseline=Read-ScreenFrame $Handle
    [LocalSearchCapture]::mouse_event(8,0,0,0,[UIntPtr]::Zero)
    Start-Sleep -Milliseconds 100
    [LocalSearchCapture]::mouse_event(16,0,0,0,[UIntPtr]::Zero)
}
function Get-VisibleMenuRow([IntPtr]$Handle,[string]$Name) {
    try {
        $root=[Windows.Automation.AutomationElement]::FromHandle($Handle)
        $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$Name)
        return $root.FindAll([Windows.Automation.TreeScope]::Descendants,$condition) |
            Where-Object { -not $_.Current.IsOffscreen -and -not $_.Current.BoundingRectangle.IsEmpty } |
            Select-Object -First 1
    } catch { return $null }
}
function Click-StyledMenuAction([IntPtr]$Handle,[string]$Name,[string]$Phase='') {
    if (-not $script:menuBaseline) { throw 'Styled menu click lacks its pre-right-click frame.' }
    $deadline=[DateTime]::UtcNow.AddSeconds(25)
    $stableSince=[DateTime]::UtcNow; $previous=''
    do {
        if ([LocalSearchCapture]::FindPopup([uint32]$app.Id) -ne [IntPtr]::Zero) {
            throw "Expected '$Name' in the styled menu before opening the original."
        }
        $element=Get-VisibleMenuRow $Handle $Name
        $original=Get-VisibleMenuRow $Handle '윈도우 원본 메뉴 전체'
        $loading=Get-VisibleMenuRow $Handle '불러오는 중…'
        if (-not $element -or -not $original -or $loading -or -not $element.Current.IsEnabled) {
            $previous=''
            Start-Sleep -Milliseconds 150
            continue
        }
        $bounds=$element.Current.BoundingRectangle
        $originalBounds=$original.Current.BoundingRectangle
        $key=("$bounds|$originalBounds")
        if ($key -ne $previous) {
            $previous=$key; $stableSince=[DateTime]::UtcNow
            Start-Sleep -Milliseconds 150
            continue
        }
        if (([DateTime]::UtcNow-$stableSince).TotalMilliseconds -lt 600) {
            Start-Sleep -Milliseconds 150
            continue
        }
        $rootBounds=Get-WindowBounds $Handle
        $x=[int]($bounds.Left+$bounds.Width/2); $y=[int]($bounds.Top+$bounds.Height/2)
        Move-Real $Handle ($x-$rootBounds.Left) ($y-$rootBounds.Top)
        Start-Sleep -Milliseconds 250
        $target=Get-VisibleMenuRow $Handle $Name
        $fallback=Get-VisibleMenuRow $Handle '윈도우 원본 메뉴 전체'
        $pointer=New-Object LocalSearchCapture+Point
        if (-not $target -or -not $fallback -or -not $target.Current.IsEnabled -or
            ("$($target.Current.BoundingRectangle)|$($fallback.Current.BoundingRectangle)") -ne $key -or
            -not [LocalSearchCapture]::GetCursorPos([ref]$pointer) -or $pointer.X -ne $x -or $pointer.Y -ne $y -or
            -not [LocalSearchCapture]::OwnPoint($Handle,$x,$y) -or [LocalSearchCapture]::GetForegroundWindow() -ne $Handle) {
            $previous=''
            continue
        }
        $frame=Read-ScreenFrame $Handle
        try {
            if (-not (Measure-RowPaint $script:menuBaseline $frame $bounds) -or
                -not (Measure-RowPaint $script:menuBaseline $frame $originalBounds)) {
                Start-Sleep -Milliseconds 150
                continue
            }
            if ($Phase) {
                $script:menuBaseline.Bitmap.Save((Join-Path $out.FullName "$Phase-before-right-click.png"),[Drawing.Imaging.ImageFormat]::Png)
                $frame.Bitmap.Save((Join-Path $out.FullName "$Phase.png"),[Drawing.Imaging.ImageFormat]::Png)
            }
            # Recheck the exact UIA geometry immediately before physical down.
            # Never retry an issued click: a failed side-effect assertion must fail.
            $target=Get-VisibleMenuRow $Handle $Name
            if (-not $target -or "$($target.Current.BoundingRectangle)" -ne "$bounds" -or
                -not $target.Current.IsEnabled -or -not [LocalSearchCapture]::OwnPoint($Handle,$x,$y)) {
                $previous=''
                continue
            }
            Write-Host "Stable, actually painted styled row '$Name' at ($x,$y)."
            [LocalSearchCapture]::mouse_event(0x0002,0,0,0,[UIntPtr]::Zero)
            Start-Sleep -Milliseconds 110
            [LocalSearchCapture]::mouse_event(0x0004,0,0,0,[UIntPtr]::Zero)
            if ($Phase) {
                Start-Sleep -Milliseconds 500
                Capture-Rect $Handle "$Phase-after-click"
            }
            return
        } finally { $frame.Bitmap.Dispose() }
    } while ([DateTime]::UtcNow -lt $deadline)
    Capture-Rect $Handle 'styled-action-not-painted-or-stable'
    throw "Refused to click '$Name': no stable, actually painted row within 25 seconds."
}
function Open-OriginalMenu([IntPtr]$Handle) {
    Click-StyledMenuAction $Handle '윈도우 원본 메뉴 전체'
    Wait-Menu $app.Id
}
function Right-Item([IntPtr]$Handle,[string]$Name) {
    $p=Item-Point $Handle $Name
    Right-Real $Handle $p[0] $p[1]
    Open-OriginalMenu $Handle
}
function Escape-Menu([IntPtr]$Handle) {
    if ([LocalSearchCapture]::FindPopup([uint32]$app.Id) -eq [IntPtr]::Zero) { throw 'Expected native popup before Esc.' }
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) { throw 'Menu owner is not the foreground window.' }
    [Windows.Forms.SendKeys]::SendWait('{ESC}')
    Wait-MenuClosed $app.Id
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) { throw 'Menu dismissal lost owner focus.' }
    $root=[Windows.Automation.AutomationElement]::FromHandle($Handle)
    foreach ($name in @('Show more options','더 많은 옵션','추가 옵션 표시','Open in MTT','MTT에서 열기','윈도우 원본 메뉴 전체')) {
        $el=Find-Element $root $name
        if ($el -and -not $el.Current.IsOffscreen -and -not $el.Current.BoundingRectangle.IsEmpty) {
            throw "Unexpected fallback UI visible after native Escape: '$name'"
        }
    }
}
function Assert-Clipboard([string[]]$Expected) {
    $deadline=[DateTime]::UtcNow.AddSeconds(8)
    $expectedSorted=@($Expected | ForEach-Object { [IO.Path]::GetFullPath($_).ToLowerInvariant() } | Sort-Object)
    do {
        Start-Sleep -Milliseconds 200
        try { $actual=@([Windows.Forms.Clipboard]::GetFileDropList() | ForEach-Object { [IO.Path]::GetFullPath($_).ToLowerInvariant() } | Sort-Object) } catch { continue }
        if (($actual -join '|') -ceq ($expectedSorted -join '|')) {
            Write-Host "Exact CF_HDROP: $($actual -join ' | ')"
            return
        }
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Expected exact clipboard paths $($expectedSorted -join '|'), actual $($actual -join '|')."
}
function Assert-ExplorerPaste([IntPtr]$MttHandle,[string[]]$Sources) {
    $destination=New-Item -ItemType Directory -Path (Join-Path $localAppData "MTT-Explorer-Transfer-$uid") -ErrorAction Stop
    $expected=@($Sources | ForEach-Object { [IO.Path]::GetFileName($_) } | Sort-Object)
    $hashes=@{}
    foreach ($source in $Sources) { $hashes[$source]=(Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash }
    $explorer=[IntPtr]::Zero
    try {
        # The clipboard was populated by the real MTT native Copy command.
        Assert-Clipboard $Sources
        $null=[LocalSearchCapture]::RemoveTopmost($MttHandle)
        $explorerExecutable=Join-Path $env:WINDIR 'explorer.exe'
        $null=Start-Process -FilePath $explorerExecutable -ArgumentList ('"{0}"' -f $destination.FullName)
        $deadline=[DateTime]::UtcNow.AddSeconds(15)
        do {
            $explorer=[LocalSearchCapture]::FindExplorerFixture($destination.Name)
            if ($explorer -ne [IntPtr]::Zero) { break }
            Start-Sleep -Milliseconds 300
        } while ([DateTime]::UtcNow -lt $deadline)
        if ($explorer -eq [IntPtr]::Zero) { throw 'No actual Explorer window with the unique disposable folder title.' }
        $explorerPid=[LocalSearchCapture]::ProcessId($explorer)
        $explorerProcess=[Diagnostics.Process]::GetProcessById([int]$explorerPid)
        try {
            $mttRid=[LocalSearchCapture]::IntegrityRid($app.Handle)
            $explorerRid=[LocalSearchCapture]::IntegrityRid($explorerProcess.Handle)
            $record=[ordered]@{
                mtt_pid=$app.Id
                mtt_integrity_rid=('0x{0:X}' -f $mttRid)
                mtt_elevated=[LocalSearchCapture]::Elevated($app.Handle)
                explorer_pid=$explorerPid
                explorer_integrity_rid=('0x{0:X}' -f $explorerRid)
                explorer_elevated=[LocalSearchCapture]::Elevated($explorerProcess.Handle)
                cross_integrity=($mttRid -ne $explorerRid)
                drag='not measured (clipboard transfer only)'
            }
            $record | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $out.FullName 'explorer-transfer-integrity.json') -Encoding UTF8
            Write-Host "MTT integrity=$($record.mtt_integrity_rid) elevated=$($record.mtt_elevated); Explorer integrity=$($record.explorer_integrity_rid) elevated=$($record.explorer_elevated)."
        } finally { $explorerProcess.Dispose() }

        Ensure-Foreground $explorer ([int]$explorerPid)
        if ([LocalSearchCapture]::FindExplorerFixture($destination.Name) -ne $explorer -or [LocalSearchCapture]::GetForegroundWindow() -ne $explorer) {
            throw 'Refuse paste outside the exact disposable Explorer window.'
        }
        Assert-Clipboard $Sources
        [Windows.Forms.SendKeys]::SendWait('^v')
        $deadline=[DateTime]::UtcNow.AddSeconds(20)
        do {
            $actual=@(Get-ChildItem -LiteralPath $destination.FullName -File | ForEach-Object Name | Sort-Object)
            if (($actual -join '|') -ceq ($expected -join '|')) {
                $allMatch=$true
                foreach ($source in $Sources) {
                    $copy=Join-Path $destination.FullName ([IO.Path]::GetFileName($source))
                    if ((Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash -cne $hashes[$source]) { $allMatch=$false; break }
                }
                if ($allMatch) { break }
            }
            Start-Sleep -Milliseconds 300
        } while ([DateTime]::UtcNow -lt $deadline)
        if (($actual -join '|') -cne ($expected -join '|') -or -not $allMatch) {
            throw 'Actual Explorer paste did not yield both expected SHA256-identical files.'
        }
        foreach ($source in $Sources) {
            if (!(Test-Path -LiteralPath $source) -or (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -cne $hashes[$source]) {
                throw 'The MTT source file was removed or altered by copy.'
            }
        }
        if ([LocalSearchCapture]::GetForegroundWindow() -eq $explorer) { Capture-Rect $explorer '02b-explorer-paste' }
        Write-Host "Explorer Ctrl+V produced exact copies with SHA256 match, source untouched: $($actual -join ' | ')."
    } finally {
        if ($explorer -ne [IntPtr]::Zero) {
            $null=[LocalSearchCapture]::CloseFixtureExplorer($explorer,$destination.Name)
        }
        Ensure-Foreground $MttHandle $app.Id
    }
}
function Assert-ContextMenuPreference([string]$Expected) {
    $env:BD_EXPECTED_MENU_STYLE=$Expected
    @'
from pathlib import Path
import os, sqlite3, time
uri = Path(os.environ["MTT_FIXTURE_STATE"]).resolve().as_uri() + "?mode=ro"
expected = os.environ["BD_EXPECTED_MENU_STYLE"]
deadline = time.monotonic() + 5
with sqlite3.connect(uri, uri=True) as db:
    while True:
        actual = db.execute("SELECT value FROM user_preferences WHERE key='context_menu_style'").fetchone()
        if actual == (expected,):
            break
        assert time.monotonic() < deadline, (actual, expected)
        time.sleep(0.1)
print("Persisted context menu style:", expected)
'@ | python '-'
    if ($LASTEXITCODE) { throw 'Context menu style was not persisted by the setting.' }
}
function Test-RenderedRadioSelected($Frame,$Row) {
    # The existing settings radio painter draws a filled dot 18px from
    # the row's left edge at the seeded 96 DPI / scale 1. Sample the actual
    # center and a blank interior patch; do not trust only UIA selection.
    $x=[int][Math]::Round($Row.Left+18); $y=[int][Math]::Round($Row.Top+$Row.Height/2)
    $fillX=[int][Math]::Round($Row.Right-24)
    if (-not $Frame.Rect.Contains($x-1,$y-1) -or -not $Frame.Rect.Contains($x+1,$y+1) -or
        -not $Frame.Rect.Contains($fillX,$y)) { throw 'The setting radio is clipped outside the actual captured frame.' }
    $fill=$Frame.Bitmap.GetPixel($fillX-$Frame.Rect.Left,$y-$Frame.Rect.Top)
    $colored=0
    for ($dy=-1;$dy -le 1;$dy++) {
        for ($dx=-1;$dx -le 1;$dx++) {
            $pixel=$Frame.Bitmap.GetPixel($x+$dx-$Frame.Rect.Left,$y+$dy-$Frame.Rect.Top)
            $contrast=[Math]::Abs([int]$pixel.R-[int]$fill.R)+[Math]::Abs([int]$pixel.G-[int]$fill.G)+[Math]::Abs([int]$pixel.B-[int]$fill.B)
            if ($contrast -ge 100) { $colored++ }
        }
    }
    return ($colored -ge 5)
}
function Set-ContextMenuStyle([IntPtr]$Handle,[string]$Label,[string]$Expected) {
    Ensure-Foreground $Handle $app.Id
    $otherLabel=if ($Expected -eq 'windows') { 'BD Explorer 메뉴' } else { '윈도우 원본 메뉴' }
    $phase="07-style-"+$Expected
    $before=Read-ScreenFrame $Handle
    try {
        [Windows.Forms.SendKeys]::SendWait('^,')
        try { $null=Wait-Visible $Handle $Label 3 }
        catch {
            [Windows.Forms.SendKeys]::SendWait('^f')
            Start-Sleep -Milliseconds 300
            [Windows.Forms.Clipboard]::SetText('메뉴 스타일')
            [Windows.Forms.SendKeys]::SendWait('^v')
            Start-Sleep -Milliseconds 500
            [Windows.Forms.SendKeys]::SendWait('{ENTER}')
            $null=Wait-Visible $Handle $Label
        }
        $deadline=[DateTime]::UtcNow.AddSeconds(20)
        $stableSince=[DateTime]::UtcNow; $previous=''; $clicked=$false
        do {
            $choice=Get-VisibleMenuRow $Handle $Label
            $other=Get-VisibleMenuRow $Handle $otherLabel
            if (-not $choice -or -not $other -or -not $choice.Current.IsEnabled) {
                $previous=''
                Start-Sleep -Milliseconds 150
                continue
            }
            $rect=$choice.Current.BoundingRectangle; $otherRect=$other.Current.BoundingRectangle
            $key="$rect|$otherRect"
            if ($key -ne $previous) {
                $previous=$key; $stableSince=[DateTime]::UtcNow
                Start-Sleep -Milliseconds 150
                continue
            }
            if (([DateTime]::UtcNow-$stableSince).TotalMilliseconds -lt 600) {
                Start-Sleep -Milliseconds 150
                continue
            }
            $bounds=Get-WindowBounds $Handle
            $x=[int]($rect.Left+$rect.Width/2); $y=[int]($rect.Top+$rect.Height/2)
            Move-Real $Handle ($x-$bounds.Left) ($y-$bounds.Top)
            Start-Sleep -Milliseconds 250
            $choice=Get-VisibleMenuRow $Handle $Label
            $other=Get-VisibleMenuRow $Handle $otherLabel
            $pointer=New-Object LocalSearchCapture+Point
            if (-not $choice -or -not $other -or -not $choice.Current.IsEnabled -or
                ("$($choice.Current.BoundingRectangle)|$($other.Current.BoundingRectangle)") -ne $key -or
                -not [LocalSearchCapture]::GetCursorPos([ref]$pointer) -or $pointer.X -ne $x -or $pointer.Y -ne $y -or
                -not [LocalSearchCapture]::OwnPoint($Handle,$x,$y) -or [LocalSearchCapture]::GetForegroundWindow() -ne $Handle) {
                $previous=''
                continue
            }
            $frame=Read-ScreenFrame $Handle
            try {
                if (-not (Measure-RowPaint $before $frame $rect) -or -not (Measure-RowPaint $before $frame $otherRect) -or
                    (Test-RenderedRadioSelected $frame $rect) -or -not (Test-RenderedRadioSelected $frame $otherRect)) {
                    Start-Sleep -Milliseconds 150
                    continue
                }
                $frame.Bitmap.Save((Join-Path $out.FullName "$phase-before-click.png"),[Drawing.Imaging.ImageFormat]::Png)
                $choice=Get-VisibleMenuRow $Handle $Label
                if (-not $choice -or "$($choice.Current.BoundingRectangle)" -ne "$rect" -or
                    -not $choice.Current.IsEnabled -or -not [LocalSearchCapture]::OwnPoint($Handle,$x,$y)) {
                    $previous=''
                    continue
                }
                Write-Host "Actually painted settings radio: '$otherLabel' selected; click '$Label' once at ($x,$y)."
                [LocalSearchCapture]::mouse_event(0x0002,0,0,0,[UIntPtr]::Zero)
                Start-Sleep -Milliseconds 110
                [LocalSearchCapture]::mouse_event(0x0004,0,0,0,[UIntPtr]::Zero)
                $clicked=$true
                break
            } finally { $frame.Bitmap.Dispose() }
        } while ([DateTime]::UtcNow -lt $deadline)
        if (-not $clicked) { throw "No stable, actually painted unselected settings radio '$Label'; refused click." }
        Start-Sleep -Milliseconds 500
        Capture-Rect $Handle "$phase-after-click"
        Assert-ContextMenuPreference $Expected
        $deadline=[DateTime]::UtcNow.AddSeconds(8)
        $painted=$false
        do {
            $choice=Get-VisibleMenuRow $Handle $Label
            $other=Get-VisibleMenuRow $Handle $otherLabel
            if ($choice -and $other) {
                $frame=Read-ScreenFrame $Handle
                try {
                    if ((Test-RenderedRadioSelected $frame $choice.Current.BoundingRectangle) -and
                        -not (Test-RenderedRadioSelected $frame $other.Current.BoundingRectangle)) {
                        $frame.Bitmap.Save((Join-Path $out.FullName "$phase.png"),[Drawing.Imaging.ImageFormat]::Png)
                        $painted=$true
                        break
                    }
                } finally { $frame.Bitmap.Dispose() }
            }
            Start-Sleep -Milliseconds 200
        } while ([DateTime]::UtcNow -lt $deadline)
        if (-not $painted) { throw "Persisted '$Expected', but selected radio did not visually update." }
        Write-Host "Actual painted settings selection and persisted mode agree: $Expected."
    } catch {
        # Never click twice or hide the failing state. The artifact must show
        # the real control/notification even when the DB assertion fails.
        Capture-Rect $Handle "$phase-failure"
        throw
    } finally { $before.Bitmap.Dispose() }

    [Windows.Forms.SendKeys]::SendWait('{ESC}')
    $deadline=[DateTime]::UtcNow.AddSeconds(5)
    do {
        if (-not (Get-VisibleMenuRow $Handle $Label)) { return }
        Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $deadline)
    throw 'Settings dialog did not close.'
}

function Assert-RegisteredVerb([string]$Phase) {
    $deadline=[DateTime]::UtcNow.AddSeconds(12)
    do {
        if (Test-Path -LiteralPath $marker) { break }
        Start-Sleep -Milliseconds 250
    } while ([DateTime]::UtcNow -lt $deadline)
    if (-not (Test-Path -LiteralPath $marker)) { throw "$Phase registered Shell verb did not execute." }
    if ([IO.File]::ReadAllText($marker) -ine $probe) { throw "$Phase Shell verb used the wrong fixture path." }
    Write-Host "$Phase real registered Shell verb invoked for exact fixture path."
}
$app=$null
$script:menuBaseline=$null
$registeredExt=$false
$registeredProg=$false
try {
    if ((Test-Path $extKey) -or (Test-Path $progKey)) { throw 'Unexpected proof registry collision.' }
    # Per-user static Shell association, not an app-side fake item.
    $null=New-Item -Path $extKey
    $registeredExt=$true
    Set-Item -LiteralPath $extKey -Value $progId
    $null=New-Item -Path $progKey
    $registeredProg=$true
    Set-Item -LiteralPath $progKey -Value 'MTT synthetic shell proof file'
    $verbKey=Join-Path $progKey 'shell\mtt_native_popup_proof'
    $null=New-Item -Path $verbKey -Force
    Set-Item -LiteralPath $verbKey -Value $verbLabel
    $commandKey=Join-Path $verbKey 'command'
    $null=New-Item -Path $commandKey
    $powerShell=Join-Path $PSHOME 'powershell.exe'
    if (-not (Test-Path $powerShell)) { $powerShell=(Get-Command powershell.exe).Source }
    Set-Item -LiteralPath $commandKey -Value ('"{0}" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{1}" "%1"' -f $powerShell,$commandScript)
    [LocalSearchCapture]::SHChangeNotify(0x08000000,0,[IntPtr]::Zero,[IntPtr]::Zero)

    $app=Start-Process -FilePath $exe -ArgumentList @('--open-folder',('"{0}"' -f $fixture.FullName)) -WorkingDirectory (Split-Path $exe) -PassThru
    $hwnd=[IntPtr]::Zero
    for ($attempt=0;$attempt -lt 45;$attempt++) {
        $app.Refresh()
        if ($app.HasExited) { throw "Application exited: $($app.ExitCode)" }
        $hwnd=[LocalSearchCapture]::FindVisibleMainWindow([uint32]$app.Id)
        if ($hwnd -ne [IntPtr]::Zero) { break }
        Start-Sleep -Seconds 1
    }
    if ($hwnd -eq [IntPtr]::Zero) { throw 'No visible MTT window' }
    $elevated=[LocalSearchCapture]::Elevated($app.Handle)
    Write-Host "Actual MTT token elevated=$elevated"
    if ($ExpectElevated -and -not $elevated) { throw 'Expected actual elevated candidate process.' }
    $null=[LocalSearchCapture]::ShowWindowAsync($hwnd,3)
    Ensure-Foreground $hwnd $app.Id
    $null=Wait-Visible $hwnd 'Alpha.txt'
    $r=Get-WindowBounds $hwnd
    if ([LocalSearchCapture]::GetDpiForWindow($hwnd) -ne 96 -or ($r.Right-$r.Left) -lt 950 -or ($r.Bottom-$r.Top) -lt 650) {
        throw 'Unexpected desktop geometry; refuse unverified pointer.'
    }

    [Windows.Forms.Clipboard]::Clear()
    $menu=Right-Item $hwnd 'Alpha.txt'
    Record-Menu $menu '01-single-file'
    Assert-FavoriteMenu $menu
    Menu-Action $menu '^(Copy|복사)(?:\t.*)?$'
    Wait-MenuClosed $app.Id
    Assert-Clipboard @($alpha)

    $p=Item-Point $hwnd 'Alpha.txt'
    Click-Real $hwnd $p[0] $p[1]
    $p=Item-Point $hwnd 'Bravo.txt'
    Click-Real $hwnd $p[0] $p[1] -Modifier Ctrl
    [Windows.Forms.Clipboard]::Clear()
    $menu=Right-Item $hwnd 'Alpha.txt'
    Record-Menu $menu '02-multi-file'
    Assert-FavoriteMenu $menu
    Menu-Action $menu '^(Copy|복사)(?:\t.*)?$'
    Wait-MenuClosed $app.Id
    Assert-Clipboard @($alpha,$bravo)
    if ($ExplorerTransfer) { Assert-ExplorerPaste $hwnd @($alpha,$bravo) }

    $systemFavoriteBefore=Read-SystemQuickAccessVerb
    if ($systemFavoriteBefore) { Write-Host "Independent Windows Shell baseline favorite verb: $systemFavoriteBefore" }
    else { Write-Warning 'Independent Windows Shell FolderItem.Verbs did not expose a readable favorite verb; OS state not independently proven.' }
    $folderPoint=Item-Point $hwnd 'Folder'
    Right-Real $hwnd $folderPoint[0] $folderPoint[1]
    $null=Wait-Visible $hwnd '즐겨찾기 추가'
    $null=Wait-Visible $hwnd '윈도우 원본 메뉴 전체'
    Click-StyledMenuAction $hwnd '즐겨찾기 추가' '03a-styled-folder-root'
    Assert-FavoriteStored 1
    Assert-SystemFavoriteUnchanged $systemFavoriteBefore
    Capture-Rect $hwnd '03b-favorite-pinned'

    # Use the same file-view row, not the newly created sidebar favorite.
    Right-Real $hwnd $folderPoint[0] $folderPoint[1]
    $null=Wait-Visible $hwnd '즐겨찾기에서 제거'
    Click-StyledMenuAction $hwnd '즐겨찾기에서 제거' '03d-styled-favorite-remove'
    Assert-FavoriteStored 0
    Assert-SystemFavoriteUnchanged $systemFavoriteBefore

    Right-Real $hwnd $folderPoint[0] $folderPoint[1]
    $menu=Open-OriginalMenu $hwnd
    Record-Menu $menu '03-folder'
    $pin=Assert-FavoriteMenu $menu 'pin'
    Menu-Action $menu ('^'+[regex]::Escape($pin.Name)+'$')
    Wait-MenuClosed $app.Id
    Assert-FavoriteStored 1
    Assert-SystemFavoriteUnchanged $systemFavoriteBefore
    Right-Real $hwnd $folderPoint[0] $folderPoint[1]
    $menu=Open-OriginalMenu $hwnd
    Record-Menu $menu '03c-already-favorited-folder'
    $unpin=Assert-FavoriteMenu $menu 'unpin'
    if ($unpin.Position -ne $pin.Position) { throw 'BD Explorer favorite changed native position after pinning.' }
    Menu-Action $menu ('^'+[regex]::Escape($unpin.Name)+'$')
    Wait-MenuClosed $app.Id
    Assert-FavoriteStored 0
    Assert-SystemFavoriteUnchanged $systemFavoriteBefore
    # The previous grid row was visible in the upper half; the lower half is
    # blank content for this small fixture on the verified 96-DPI maximized UI.
    Right-Real $hwnd 330 530
    $menu=Open-OriginalMenu $hwnd
    Record-Menu $menu '04-folder-background'
    Assert-FavoriteMenu $menu
    $newItem=Menu-Items $menu | Where-Object { ($_.Current.Name -replace '&','') -match '^(New|새로 만들기)$' } | Select-Object -First 1
    if (-not $newItem) { throw 'Folder background native menu lacks New submenu.' }
    Escape-Menu $hwnd
    Right-Real $hwnd 330 530
    $null=Wait-Visible $hwnd '윈도우 원본 메뉴 전체'
    # Wait for the real Shell snapshot, then hover the styled New heading.
    # A shortcut or text document is supplied by the Shell, not the local
    # folder-only fallback. This exercises the lazy submenu's synthetic ID.
    Start-Sleep -Milliseconds 1500
    $lazyChild=$null
    $deadline=[DateTime]::UtcNow.AddSeconds(8)
    do {
        $newHeading=Wait-Visible $hwnd '새로 만들기' 3
        $rect=$newHeading.Current.BoundingRectangle
        $x=[int]($rect.Left+$rect.Width/2); $y=[int]($rect.Top+$rect.Height/2)
        if (-not [LocalSearchCapture]::OwnPoint($hwnd,$x,$y)) { throw 'Refuse hover outside the verified application.' }
        $null=[LocalSearchCapture]::SetCursorPos($x,$y)
        Start-Sleep -Milliseconds 400
        $root=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
        foreach ($name in @('Shortcut','Text Document','Text document','바로 가기','텍스트 문서')) {
            $candidate=Find-Element $root $name
            if ($candidate -and -not $candidate.Current.IsOffscreen -and -not $candidate.Current.BoundingRectangle.IsEmpty) {
                $lazyChild=$name
                break
            }
        }
    } while (-not $lazyChild -and [DateTime]::UtcNow -lt $deadline)
    if ([LocalSearchCapture]::FindPopup([uint32]$app.Id) -ne [IntPtr]::Zero) { throw 'Styled lazy submenu opened a native popup unexpectedly.' }
    Capture-Rect $hwnd '04a-styled-new-lazy-submenu'
    if ($lazyChild) { Write-Host "Actual styled Shell lazy child: $lazyChild" }
    else { Write-Warning 'Stock New submenu had no recognized non-folder child exposed on this runner; original remains available. Lazy child presence not proven.' }
    [Windows.Forms.SendKeys]::SendWait('{ESC}')
    Start-Sleep -Milliseconds 300
    # No hover into a submenu. The registered Shell verb must appear in
    # the root styled menu while the real original remains a separate action.
    $probePoint=Item-Point $hwnd $probeName
    Right-Real $hwnd $probePoint[0] $probePoint[1]
    $null=Wait-Visible $hwnd $verbLabel
    $null=Wait-Visible $hwnd '윈도우 원본 메뉴 전체'
    Click-StyledMenuAction $hwnd $verbLabel '05a-styled-shell-verb-root'
    Assert-RegisteredVerb 'Styled first-level'
    Remove-Item -LiteralPath $marker
    Ensure-Foreground $hwnd $app.Id

    $menu=Right-Item $hwnd $probeName
    Record-Menu $menu '05-registered-native-verb'
    Menu-Action $menu ('^'+[regex]::Escape($verbLabel)+'$')
    Wait-MenuClosed $app.Id
    Assert-RegisteredVerb 'Original Windows'
    # The real verb launches a separate process that can legitimately steal
    # foreground activation. Reacquire only the verified app before sending
    # subsequent physical keyboard input, preserving all Shell assertions.
    Ensure-Foreground $hwnd $app.Id

    # Search result from a deeper folder must still resolve to the actual item.
    $searchMode=Wait-Visible $hwnd '파일·폴더 이름 검색 (하위 폴더 포함). 클릭하면 내용 검색으로 전환합니다.'
    Input-Search $hwnd $searchMode 'ShellSearchInner'
    $null=Wait-Visible $hwnd 'ShellSearchInner.txt'
    [Windows.Forms.Clipboard]::Clear()
    $menu=Right-Item $hwnd 'ShellSearchInner.txt'
    Record-Menu $menu '06-recursive-search-result'
    Menu-Action $menu '^(Copy|복사)(?:\t.*)?$'
    Wait-MenuClosed $app.Id
    Assert-Clipboard @($inner)
    # The style setting is applied through the actual UI, not a fixture DB edit.
    Set-ContextMenuStyle $hwnd '윈도우 원본 메뉴' 'windows'
    $null=$app.CloseMainWindow()
    if (-not $app.WaitForExit(20000)) { throw 'Fixture application did not exit cleanly before preference restart.' }
    $app=Start-Process -FilePath $exe -ArgumentList @('--open-folder',('"{0}"' -f $fixture.FullName)) -WorkingDirectory (Split-Path $exe) -PassThru
    $hwnd=[IntPtr]::Zero
    for ($attempt=0;$attempt -lt 45;$attempt++) {
        $app.Refresh()
        if ($app.HasExited) { throw "Restarted application exited: $($app.ExitCode)" }
        $hwnd=[LocalSearchCapture]::FindVisibleMainWindow([uint32]$app.Id)
        if ($hwnd -ne [IntPtr]::Zero) { break }
        Start-Sleep -Seconds 1
    }
    if ($hwnd -eq [IntPtr]::Zero) { throw 'No visible window after preference restart.' }
    $null=[LocalSearchCapture]::ShowWindowAsync($hwnd,3)
    Ensure-Foreground $hwnd $app.Id
    Assert-ContextMenuPreference 'windows'
    $folderPoint=Item-Point $hwnd 'Folder'
    Right-Real $hwnd $folderPoint[0] $folderPoint[1]
    $menu=Wait-Menu $app.Id
    Record-Menu $menu '08-direct-windows-folder-after-restart'
    $pin=Assert-FavoriteMenu $menu 'pin'
    Menu-Action $menu ('^'+[regex]::Escape($pin.Name)+'$')
    Wait-MenuClosed $app.Id
    Assert-FavoriteStored 1
    Assert-SystemFavoriteUnchanged $systemFavoriteBefore
    Right-Real $hwnd $folderPoint[0] $folderPoint[1]
    $menu=Wait-Menu $app.Id
    Record-Menu $menu '08b-direct-windows-folder-unpin'
    $unpin=Assert-FavoriteMenu $menu 'unpin'
    if ($unpin.Position -ne $pin.Position) { throw 'Direct native favorite changed position after pinning.' }
    Menu-Action $menu ('^'+[regex]::Escape($unpin.Name)+'$')
    Wait-MenuClosed $app.Id
    Assert-FavoriteStored 0
    Assert-SystemFavoriteUnchanged $systemFavoriteBefore

    Remove-Item -LiteralPath $marker
    $probePoint=Item-Point $hwnd $probeName
    Right-Real $hwnd $probePoint[0] $probePoint[1]
    $menu=Wait-Menu $app.Id
    Record-Menu $menu '09-direct-windows-registered-verb'
    Menu-Action $menu ('^'+[regex]::Escape($verbLabel)+'$')
    Wait-MenuClosed $app.Id
    Assert-RegisteredVerb 'Direct Windows after restart'
    Ensure-Foreground $hwnd $app.Id

    Set-ContextMenuStyle $hwnd 'BD Explorer 메뉴' 'styled'
    $probePoint=Item-Point $hwnd $probeName
    Right-Real $hwnd $probePoint[0] $probePoint[1]
    $null=Wait-Visible $hwnd $verbLabel
    $null=Wait-Visible $hwnd '윈도우 원본 메뉴 전체'
    $menu=Open-OriginalMenu $hwnd
    Escape-Menu $hwnd
    Write-Host 'PASS: styled root Shell verb, original fallback, direct native style after restart, exact persisted favorites in both, single/multi clipboard, background and recursive search.'

} finally {
    if ($script:menuBaseline) { $script:menuBaseline.Bitmap.Dispose() }
    if ($app) {
        $app.Refresh()
        if (-not $app.HasExited) {
            if ([LocalSearchCapture]::FindPopup([uint32]$app.Id) -ne [IntPtr]::Zero -and [LocalSearchCapture]::GetForegroundWindow() -eq $hwnd) {
                [Windows.Forms.SendKeys]::SendWait('{ESC}')
            }
            $null=$app.CloseMainWindow()
            if (-not $app.WaitForExit(10000)) { $app.Kill(); $app.WaitForExit() }
        }
    }
    if ($registeredExt) { Remove-Item -LiteralPath $extKey -Recurse -Force }
    if ($registeredProg) { Remove-Item -LiteralPath $progKey -Recurse -Force }
    [LocalSearchCapture]::SHChangeNotify(0x08000000,0,[IntPtr]::Zero,[IntPtr]::Zero)
}
