# Run on disposable Windows Actions with the exact bundled BD Explorer binary.
# Deliberately does not send synthetic WM_IME_* messages or Unicode KEYEVENTF_UNICODE.
param([Parameter(Mandatory=$true)][string]$Candidate)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP -or -not $env:GITHUB_WORKSPACE) {
    throw 'Run this native keyboard smoke on a disposable GitHub Actions runner.'
}
Add-Type -AssemblyName @('UIAutomationClient','UIAutomationTypes','System.Drawing','System.Windows.Forms')
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
public static class TypeaheadNative {
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("dwmapi.dll")] public static extern int DwmFlush();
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
    public static bool OwnPoint(IntPtr hwnd, int x, int y) {
        return GetAncestor(WindowFromPoint(new Point { X=x,Y=y }), 2)==hwnd;
    }
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] private static extern IntPtr GetKeyboardLayout(uint thread);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] private static extern IntPtr LoadKeyboardLayout(string layout, uint flags);
    [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint mapType);
    [DllImport("imm32.dll")] private static extern bool ImmIsIME(IntPtr layout);
    [DllImport("imm32.dll")] private static extern IntPtr ImmGetDefaultIMEWnd(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam, uint flags, uint timeout, out IntPtr result);
    public static int Language(IntPtr hwnd) {
        uint pid;
        return (int)(GetKeyboardLayout(GetWindowThreadProcessId(hwnd,out pid)).ToInt64() & 0xffff);
    }
    public static bool IsIME(IntPtr hwnd) {
        uint pid;
        return ImmIsIME(GetKeyboardLayout(GetWindowThreadProcessId(hwnd,out pid)));
    }
    public static bool RequestLanguage(IntPtr hwnd, string language) {
        IntPtr layout=LoadKeyboardLayout(language,0);
        return layout!=IntPtr.Zero && PostMessage(hwnd,0x0050,IntPtr.Zero,layout);
    }
    public static int ConversionMode(IntPtr hwnd) {
        var ime=ImmGetDefaultIMEWnd(hwnd);
        if (ime==IntPtr.Zero) return -1;
        IntPtr result;
        var ok=SendMessageTimeout(ime,0x0283,new IntPtr(1),IntPtr.Zero,2,800,out result);
        return ok==IntPtr.Zero ? -1 : result.ToInt32();
    }
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, int data, UIntPtr extra);
}
'@
$null = [TypeaheadNative]::SetThreadDpiAwarenessContext([IntPtr](-4))

$fixture=New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'BD-Explorer-IME-Fixture') -Force
0..239 | ForEach-Object { [IO.File]::WriteAllText((Join-Path $fixture.FullName ('a{0:D4}.txt' -f $_)), 'Synthetic fixture') }
$latin='abc-target.txt'
$first='가가-decoy.txt'
$second='가나가-decoy.txt'
$target='가나다-target.txt'
foreach ($name in @($latin,$first,$second,$target)) { [IO.File]::WriteAllText((Join-Path $fixture.FullName $name), 'Synthetic fixture') }
$rootApp=@(Get-ChildItem -LiteralPath $Candidate -Recurse -Filter 'mtt-file-manager.exe' -File)
if ($rootApp.Count -ne 1) { throw 'Expected exactly one candidate executable.' }
$exe=$rootApp[0].FullName
$profile=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager'
$state=Join-Path $profile 'state\app_state.db'
if (Test-Path $state) { throw 'Expected a clean runner profile.' }
$diag=Join-Path $profile 'logs\diagnostic.log'
$env:MTT_FIXTURE_STATE=$state
$seed=@'
import os,sqlite3,json
from pathlib import Path
p=Path(os.environ["MTT_FIXTURE_STATE"])
p.parent.mkdir(parents=True,exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute("CREATE TABLE user_preferences (key TEXT PRIMARY KEY,value TEXT)")
    db.executemany("INSERT INTO user_preferences VALUES (?,?)", [
        ("language","en"),("theme_mode","light"),("view_mode","list"),
        ("type_to_search","false"),("diagnostic_mode","true"),
        ("interface_scale","1"),("list_stripes_enabled","false"),("show_preview_panel","false"),
        ("hover_preview","false"),("dual_panel_enabled","false"),("minimize_to_tray","false"),
        ("window_is_maximized","true"),
    ])
    def cols(names):
        return {"columns":[{"id":name,"visible":True,"width":300.0 if name=="Name" else 160.0} for name in names]}
    layout={"files":cols(["Name","Date","Type","Size"]),"computer":cols(["Name","TotalSpace","FreeSpace"]),"recycle_bin":cols(["Name","Date","Type","Size"])}
    db.execute("INSERT INTO user_preferences VALUES ('list_columns',?)",(json.dumps(layout),))
'@
# Windows PowerShell 5.1 strips embedded quotes from a multiline native
# python -c argument. A temporary synthetic script avoids any argv parsing.
$seedPath=Join-Path $env:RUNNER_TEMP ("BD-Explorer-IME-seed-"+[guid]::NewGuid().ToString("N")+".py")
[IO.File]::WriteAllText($seedPath,$seed,[Text.UTF8Encoding]::new($false))
try {
    & python $seedPath
    if ($LASTEXITCODE) { throw 'Could not seed fixture profile.' }
} finally { Remove-Item -LiteralPath $seedPath -Force }
$out=New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE 'typeahead-ime-proof') -Force
$proof=[ordered]@{appSha256=(Get-FileHash -LiteralPath $exe).Hash; os=(Get-CimInstance Win32_OperatingSystem).Caption; dpi=$null; latin='not-run'; koreanLayout=$null; koreanImeVisible=$null; koreanImeMode=$null; nativeIme='not-run'; preeditEvents=0; commitEvents=0; selections=[ordered]@{}; handoff=[ordered]@{}; error=$null}
$ws=New-Object -ComObject WScript.Shell
function Find-Element {
    param($Root,[string]$Name)
    $condition = [Windows.Automation.PropertyCondition]::new(
        [Windows.Automation.AutomationElement]::NameProperty,$Name
    )
    $Root.FindFirst([Windows.Automation.TreeScope]::Descendants,$condition)
}

function Ensure-Foreground([IntPtr]$Handle,[int]$ProcessId) {
    for ($i=0;$i -lt 5;$i++) {
        if ([TypeaheadNative]::GetForegroundWindow() -eq $Handle) { return }
        $old = [TypeaheadNative]::GetForegroundWindow()
        if ([TypeaheadNative]::Title($old) -eq 'Microsoft account') {
            $null = [TypeaheadNative]::ShowWindowAsync($old,6)
        }
        $null = $ws.AppActivate($ProcessId)
        $null = [TypeaheadNative]::SetForegroundWindow($Handle)
        Start-Sleep -Milliseconds 400
    }
    if ([TypeaheadNative]::GetForegroundWindow() -ne $Handle) {
        $target = New-Object TypeaheadNative+Rect
        if (-not [TypeaheadNative]::GetWindowRect($Handle,[ref]$target)) { throw 'Missing MTT bounds' }
        $screen = [Windows.Forms.Screen]::FromHandle($Handle).WorkingArea
        $visible = [Drawing.Rectangle]::Intersect($screen,[Drawing.Rectangle]::FromLTRB($target.Left,$target.Top,$target.Right,$target.Bottom))
        $null = [TypeaheadNative]::ForegroundByClick($Handle,[int]($visible.Left + .65*$visible.Width),[int]($visible.Top + .80*$visible.Height))
    }
    if ([TypeaheadNative]::GetForegroundWindow() -ne $Handle) { throw 'MTT is not in the foreground; keyboard input was not sent.' }
}

function Get-WindowBounds([IntPtr]$Handle) {
    $r=New-Object TypeaheadNative+Rect
    if (-not [TypeaheadNative]::GetWindowRect($Handle,[ref]$r)) { throw 'Missing window bounds' }
    return $r
}

function Assert-Foreground([IntPtr]$Handle) {
    if ([TypeaheadNative]::GetForegroundWindow() -ne $Handle) { throw 'Target lost keyboard focus.' }
}
function Key-Down([byte]$vk) { [TypeaheadNative]::keybd_event($vk,[byte]([TypeaheadNative]::MapVirtualKey($vk,0) -band 0xff),0,[UIntPtr]::Zero) }
function Key-Up([byte]$vk) { [TypeaheadNative]::keybd_event($vk,[byte]([TypeaheadNative]::MapVirtualKey($vk,0) -band 0xff),2,[UIntPtr]::Zero) }
function Send-Key([byte]$vk) {
    Assert-Foreground $hwnd
    Key-Down $vk
    try { Start-Sleep -Milliseconds 80 } finally { Key-Up $vk }
    Start-Sleep -Milliseconds 130
}
function Send-Ctrl([byte]$vk) {
    Assert-Foreground $hwnd
    Key-Down 0x11
    try { Start-Sleep -Milliseconds 150; Send-Key $vk; Start-Sleep -Milliseconds 400 }
    finally { Key-Up 0x11 }
}
function Switch-Language([int]$expected,[string]$klid) {
    Assert-Foreground $hwnd
    if ([TypeaheadNative]::Language($hwnd) -eq $expected) { return $true }
    $null=[TypeaheadNative]::RequestLanguage($hwnd,$klid)
    Start-Sleep -Milliseconds 950
    if ([TypeaheadNative]::Language($hwnd) -eq $expected) { return $true }
    for ($i=0;$i -lt 4;$i++) {
        Assert-Foreground $hwnd
        Key-Down 0x5B
        try { Key-Down 0x20; Start-Sleep -Milliseconds 150; Key-Up 0x20 }
        finally { Key-Up 0x5B }
        Start-Sleep -Milliseconds 1000
        if ([TypeaheadNative]::GetForegroundWindow() -ne $hwnd) {
            Ensure-Foreground $hwnd $app.Id
        }
        if ([TypeaheadNative]::Language($hwnd) -eq $expected) { return $true }
    }
    return $false
}
function Ensure-HangulMode {
    if (-not (Switch-Language 0x0412 '00000412')) { throw 'Native Korean keyboard lost.' }
    $mode=[TypeaheadNative]::ConversionMode($hwnd)
    if ($mode -ge 0 -and ($mode -band 1) -eq 0) {
        Send-Key 0x15
        Start-Sleep -Milliseconds 600
    }
}
function Find-Visible([string]$Name) {
    $tree=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
    $el=Find-Element $tree $Name
    if ($el -and -not $el.Current.IsOffscreen -and -not $el.Current.BoundingRectangle.IsEmpty) { return $el }
}
function Save-Screen([string]$Name) {
    Assert-Foreground $hwnd
    $null=[TypeaheadNative]::DwmFlush()
    $r=Get-WindowBounds $hwnd
    $screen=[Windows.Forms.Screen]::FromHandle($hwnd).Bounds
    $bounds=[Drawing.Rectangle]::Intersect($screen,[Drawing.Rectangle]::FromLTRB($r.Left,$r.Top,$r.Right,$r.Bottom))
    $bmp=[Drawing.Bitmap]::new($bounds.Width,$bounds.Height)
    $g=[Drawing.Graphics]::FromImage($bmp)
    try {
        $g.CopyFromScreen($bounds.Left,$bounds.Top,0,0,$bounds.Size)
        $bmp.Save((Join-Path $out.FullName "$Name.png"),[Drawing.Imaging.ImageFormat]::Png)
    } finally { $g.Dispose(); $bmp.Dispose() }
}
function Count-SelectionPixels($Element) {
    # Exact settled light-theme selection fill, not an arbitrary changed pixel or UIA inference.
    $b=$Element.Current.BoundingRectangle
    $r=Get-WindowBounds $hwnd
    $screen=[Windows.Forms.Screen]::FromHandle($hwnd).Bounds
    $rect=[Drawing.Rectangle]::Intersect($screen,[Drawing.Rectangle]::FromLTRB(
        [int][Math]::Ceiling($b.Left),[int][Math]::Ceiling($b.Top),[int][Math]::Floor($b.Right),[int][Math]::Floor($b.Bottom)))
    if ($rect.Top -lt $r.Top+95 -or $rect.Bottom -gt $r.Bottom-15 -or $rect.Left -lt $r.Left+150 -or $rect.Width -lt 10 -or $rect.Height -lt 10) { return 0 }
    $bmp=[Drawing.Bitmap]::new($rect.Width,$rect.Height)
    $g=[Drawing.Graphics]::FromImage($bmp)
    try {
        $g.CopyFromScreen($rect.Left,$rect.Top,0,0,$rect.Size)
        $matched=0
        for ($x=0;$x -lt $rect.Width;$x+=2) {
            for ($y=0;$y -lt $rect.Height;$y+=2) {
                $c=$bmp.GetPixel($x,$y)
                if ($c.R -eq 200 -and $c.G -eq 220 -and $c.B -eq 240) { $matched++ }
            }
        }
        return $matched
    } finally { $g.Dispose(); $bmp.Dispose() }
}
function Wait-Selected([string]$Name,[string]$Phase,[int]$Seconds=12) {
    $end=[DateTime]::UtcNow.AddSeconds($Seconds)
    do {
        Assert-Foreground $hwnd
        try { $el=Find-Visible $Name } catch { $el=$null }
        if ($el) {
            $pixels=Count-SelectionPixels $el
            if ($pixels -ge 100) {
                $proof.selections[$Phase]=[ordered]@{name=$Name; matchingLightPixelsSampled=$pixels; bounds=$el.Current.BoundingRectangle.ToString()}
                Save-Screen $Phase
                return
            }
        }
        Start-Sleep -Milliseconds 220
    } while ([DateTime]::UtcNow -lt $end)
    Save-Screen "failed-$Phase"
    throw "No visible selected row '$Name' during '$Phase'."
}
function Assert-CopyPath([string]$Name) {
    Assert-Foreground $hwnd
    [Windows.Forms.Clipboard]::Clear()
    Send-Ctrl 0x43
    $deadline=[DateTime]::UtcNow.AddSeconds(8)
    $expected=Join-Path $fixture.FullName $Name
    do {
        $paths=@([Windows.Forms.Clipboard]::GetFileDropList())
        if ($paths.Count -eq 1 -and $paths[0] -ceq $expected) { return }
        Start-Sleep -Milliseconds 230
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Expected exact selected file CF_HDROP '$expected'; got $($paths -join ',')."
}
function Update-ImeEvidence {
    if (Test-Path $diag) {
        $events=@(Get-Content -LiteralPath $diag | Where-Object { $_ -match 'component=file_typeahead event=ime_(preedit|commit)\b' })
        $events | Set-Content -LiteralPath (Join-Path $out.FullName 'native-ime-event-types.log') -Encoding UTF8
        $proof.preeditEvents=@($events | Where-Object {$_ -match 'event=ime_preedit\b'}).Count
        $proof.commitEvents=@($events | Where-Object {$_ -match 'event=ime_commit\b'}).Count
    }
}
function Focused-Edit {
    $el=[Windows.Automation.AutomationElement]::FocusedElement
    if (-not $el -or $el.Current.ProcessId -ne $app.Id -or $el.Current.ControlType -ne [Windows.Automation.ControlType]::Edit) { throw 'Expected a real focused text editor in candidate.' }
    return $el
}
function Read-Editor {
    $null=Focused-Edit
    $p=$null
    $el=Focused-Edit
    if ($el.TryGetCurrentPattern([Windows.Automation.ValuePattern]::Pattern,[ref]$p)) { return $p.Current.Value }
    [Windows.Forms.Clipboard]::Clear()
    Send-Ctrl 0x41
    Send-Ctrl 0x43
    Start-Sleep -Milliseconds 500
    if ([Windows.Forms.Clipboard]::ContainsFileDropList()) {throw 'Clipboard came from file list, not focused editor.'}
    return [Windows.Forms.Clipboard]::GetText()
}
function Click-Verified($Element) {
    Assert-Foreground $hwnd
    $b=$Element.Current.BoundingRectangle
    $x=[int]($b.Left+$b.Width/2); $y=[int]($b.Top+$b.Height/2)
    if (-not [TypeaheadNative]::OwnPoint($hwnd,$x,$y)) {throw 'Click target outside verified foreground window.'}
    $null=[TypeaheadNative]::SetCursorPos($x,$y)
    [TypeaheadNative]::mouse_event(0x0002,0,0,0,[UIntPtr]::Zero)
    Start-Sleep -Milliseconds 90
    [TypeaheadNative]::mouse_event(0x0004,0,0,0,[UIntPtr]::Zero)
    Start-Sleep -Milliseconds 850
}

$app=$null
$initialLanguages=$null
$languageListChanged=$false
try {
    $app=Start-Process -FilePath $exe -ArgumentList @('--open-folder',('"{0}"' -f $fixture.FullName)) -WorkingDirectory (Split-Path $exe) -PassThru
    $hwnd=[IntPtr]::Zero
    for ($attempt=0;$attempt -lt 45;$attempt++) {
        $app.Refresh()
        if ($app.HasExited) { throw "Candidate exited: $($app.ExitCode)" }
        $hwnd=[TypeaheadNative]::FindVisibleMainWindow([uint32]$app.Id)
        if ($hwnd -ne [IntPtr]::Zero) { break }
        Start-Sleep -Seconds 1
    }
    if ($hwnd -eq [IntPtr]::Zero) {throw 'No visible candidate window.'}
    $null=[TypeaheadNative]::ShowWindowAsync($hwnd,3)
    Ensure-Foreground $hwnd $app.Id
    $proof.dpi=[TypeaheadNative]::GetDpiForWindow($hwnd)
    $deadline=[DateTime]::UtcNow.AddSeconds(20)
    do { $firstRow=Find-Visible 'a0000.txt'; if ($firstRow) {break}; Start-Sleep -Milliseconds 250 } while ([DateTime]::UtcNow -lt $deadline)
    if (-not $firstRow -or $proof.dpi -ne 96) {throw 'Expected real 96-DPI fixture file list.'}
    Click-Verified $firstRow
    if (-not (Switch-Language 0x0409 '00000409')) {throw 'No active English keyboard for control proof.'}
    Send-Key 0x41; Send-Key 0x42; Send-Key 0x43
    Wait-Selected $latin '01-latin-prefix'
    Assert-CopyPath $latin
    $proof.latin='passed-visible-row-and-CF_HDROP'
    # Prefer existing Korean input support. Add the language profile only on
    # this ephemeral runner; never install additional packages or fake IME events.
    try {
        $initialLanguages=Get-WinUserLanguageList
        $working=Get-WinUserLanguageList
        if (-not @($working | Where-Object LanguageTag -eq 'ko-KR').Count) {
            $working.Add('ko-KR')
            Set-WinUserLanguageList -LanguageList $working -Force
            $languageListChanged=$true
        }
        $proof['registeredLanguages']=@(Get-WinUserLanguageList | ForEach-Object {
            @{tag=$_.LanguageTag; tips=@($_.InputMethodTips)}
        })
    } catch {
        $proof.nativeIme='unavailable-korean-language-profile'
        throw "Native Korean input profile unavailable: $($_.Exception.Message)"
    }
    Start-Sleep -Seconds 2
    if (-not (Switch-Language 0x0412 '00000412')) {
        $proof.nativeIme='unavailable-korean-keyboard-layout'
        throw 'Native Korean input unavailable in this runner; Korean behavior not verified.'
    }
    $proof.koreanLayout=('{0:x4}' -f [TypeaheadNative]::Language($hwnd))
    $proof.koreanImeVisible=[TypeaheadNative]::IsIME($hwnd)
    $mode=[TypeaheadNative]::ConversionMode($hwnd)
    Ensure-HangulMode
    $proof.koreanImeMode=[TypeaheadNative]::ConversionMode($hwnd)
    # Real two-set Korean keystrokes (R K / S K / E K), no Unicode injection.
    Send-Key 0x52
    Start-Sleep -Milliseconds 500
    Wait-Selected $latin '02-initial-jamo-keeps-selection'
    Send-Key 0x4B
    Start-Sleep -Milliseconds 1250
    Update-ImeEvidence
    if ($proof.preeditEvents -eq 0 -and $mode -lt 0) {
        # Some TSF IMEs don't expose IMM32 conversion mode. Toggle once and
        # retry the physical input after the ASCII prefix has expired.
        Send-Key 0x15
        Start-Sleep -Seconds 2
        Send-Key 0x52; Send-Key 0x4B
        Start-Sleep -Milliseconds 1250
        Update-ImeEvidence
    }
    if ($proof.preeditEvents -eq 0 -and -not $proof.koreanImeVisible -and $mode -lt 0) {
        $proof.nativeIme='unavailable-active-native-korean-ime'
        throw 'Korean layout registered but active native IME could not be observed.'
    }
    Wait-Selected $first '03-first-syllable-preedit'
    Send-Key 0x53; Send-Key 0x4B
    Wait-Selected $second '04-second-syllable-preedit'
    # Deliberately longer than the normal 1500ms typeahead timeout.
    Start-Sleep -Milliseconds 1850
    Send-Key 0x45; Send-Key 0x4B
    Wait-Selected $target '05-third-syllable-preedit'
    Send-Key 0x0D
    Start-Sleep -Milliseconds 900
    Wait-Selected $target '06-committed-prefix'
    Assert-CopyPath $target
    Update-ImeEvidence
    if ($proof.preeditEvents -lt 3 -or $proof.commitEvents -lt 1) {
        throw 'Visible matching alone is insufficient: native preedit and commit event proof missing.'
    }
    $proof.nativeIme='passed-real-hangul-preedit-commit-and-CF_HDROP'
    # Start another real list composition, then transfer focus while it is
    # still active. Old preedit may not modify the newly focused text editor.
    Start-Sleep -Seconds 2
    Ensure-HangulMode
    Send-Key 0x52;Send-Key 0x4B
    Wait-Selected $first '07-before-address-handoff'
    Send-Ctrl 0x4C
    Start-Sleep -Milliseconds 1100
    $address=Read-Editor
    if ($address.TrimEnd([char]92) -cne $fixture.FullName.TrimEnd([char]92)) {throw "Address handoff leaked list composition: '$address'."}
    $proof.handoff['address']='no-old-composition-leak'
    Save-Screen '08-address-after-handoff'
    Ensure-HangulMode
    Send-Ctrl 0x41
    Send-Key 0x44;Send-Key 0x4B # 아
    # Actual Hangul toggle confirms the editor composition without submitting
    # the address (Enter would navigate). Read the committed edit.
    Send-Key 0x15
    Start-Sleep -Milliseconds 950
    $newText=Read-Editor
    if ($newText -cne '아') {throw "New editor IME text missing or contaminated: '$newText'."}
    $proof.handoff['newEditorComposition']='actual-hangul-accepted'
    Save-Screen '09-address-new-korean'
    Send-Key 0x1B
    Start-Sleep -Seconds 2
    # F2 while composing, read actual rename edit, then cancel (never write).
    if ([TypeaheadNative]::ConversionMode($hwnd) -lt 0) { Send-Key 0x15 }
    Ensure-HangulMode
    Send-Key 0x52;Send-Key 0x4B
    Wait-Selected $first '10-before-rename-handoff'
    Send-Key 0x71
    Start-Sleep -Milliseconds 1000
    $rename=Read-Editor
    if ($rename -cne $first) {throw "Rename handoff leaked list composition: '$rename'."}
    $proof.handoff['rename']='no-old-composition-leak'
    Save-Screen '11-rename-after-handoff'
    Send-Key 0x1B
    Start-Sleep -Seconds 2
    # The visible local search edit is in the toolbar to the right of the
    # breadcrumb. Locate actual accessible edit bounds, not a guessed click.
    Ensure-HangulMode
    Send-Key 0x52;Send-Key 0x4B
    Wait-Selected $first '12-before-search-handoff'
    $root=[Windows.Automation.AutomationElement]::FromHandle($hwnd)
    $rb=Get-WindowBounds $hwnd
    $cond=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::Edit)
    $search=@($root.FindAll([Windows.Automation.TreeScope]::Descendants,$cond) | Where-Object {
        $b=$_.Current.BoundingRectangle
        -not $_.Current.IsOffscreen -and -not $b.IsEmpty -and $b.Top -lt ($rb.Top+130) -and $b.Left -gt ($rb.Left+($rb.Right-$rb.Left)*0.55)
    } | Sort-Object {$_.Current.BoundingRectangle.Left} -Descending)
    if ($search.Count -lt 1) {throw 'Could not locate actual visible local search edit.'}
    Click-Verified $search[0]
    Start-Sleep -Milliseconds 900
    if ((Read-Editor) -cne '') {throw 'Old file-list composition leaked into local search.'}
    $proof.handoff['search']='no-old-composition-leak'
    Save-Screen '13-search-after-handoff'
    Send-Key 0x1B
    Start-Sleep -Seconds 2
    # The first Korean row is ALREADY selected. Clicking its name slowly can
    # legitimately start inline rename (observed on the previous artifact run).
    # Instead click a genuinely different visible row and check the actual
    # editor focus before entering a file-list prefix.
    $row=Find-Visible 'a0239.txt'
    if (-not $row) {throw 'Expected a different visible file after leaving search.'}
    Click-Verified $row
    Wait-Selected 'a0239.txt' '14a-file-list-focus'
    if (-not (Switch-Language 0x0409 '00000409')) {throw 'Could not restore English keyboard.'}
    $focused=[Windows.Automation.AutomationElement]::FocusedElement
    if ($focused -and $focused.Current.ProcessId -eq $app.Id -and
        $focused.Current.ControlType -eq [Windows.Automation.ControlType]::Edit) {
        throw 'File-list return did not leave the text editor; Latin prefix not sent.'
    }
    Send-Key 0x41;Send-Key 0x42;Send-Key 0x43
    Wait-Selected $latin '14-return-to-file-prefix'
    Assert-CopyPath $latin
    $proof.handoff['returnToFiles']='passed'
} catch {
    $proof.error=$_.Exception.Message
    throw
} finally {
    Update-ImeEvidence
    $proof | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $out.FullName 'typeahead-ime.json') -Encoding UTF8
    if ($app -and -not $app.HasExited) {
        Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue
    }
    if ($languageListChanged -and $initialLanguages) {
        Set-WinUserLanguageList -LanguageList $initialLanguages -Force
    }
}
