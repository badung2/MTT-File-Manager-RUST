param([Parameter(Mandatory=$true)][string]$Candidate)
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
    public struct Rect { public int Left, Top, Right, Bottom; }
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
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, int data, UIntPtr extra);
}
'@
$null = [LocalSearchCapture]::SetThreadDpiAwarenessContext([IntPtr](-4))
$os = Get-CimInstance Win32_OperatingSystem
if ($os.Caption -notlike '*Windows*') { throw 'Capture must use a Windows desktop runner.' }
Write-Host "$($os.Caption) build $($os.BuildNumber)"


$fixture = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'MTT-Local-Search-Fixture') -Force
$deep = New-Item -ItemType Directory -Path (Join-Path $fixture.FullName 'nested\deep') -Force
$nested = $deep.Parent.FullName
[IO.File]::WriteAllText((Join-Path $deep.FullName 'mttproof-name.txt'), 'name-only')
[IO.File]::WriteAllText((Join-Path $deep.FullName 'module.php'), "<?php echo 'MTTPROOF'; ?>")
[IO.File]::WriteAllText((Join-Path $nested 'legacy.asp'), (@('CP949-BEFORE','<% Response.Write("mttproof") %> 레거시한글','CP949-AFTER') -join "`r`n"), [Text.Encoding]::GetEncoding(949))
[IO.File]::WriteAllText((Join-Path $nested 'module.vbs'), (@('UTF16-BEFORE','UTF16-CONTEXT','MsgBox "mttproof" 유니코드한글','UTF16-AFTER') -join "`r`n"), [Text.Encoding]::Unicode)
[IO.File]::WriteAllBytes((Join-Path $nested 'binary.bin'), [Text.Encoding]::UTF8.GetBytes('mttproof'))
[IO.File]::WriteAllBytes((Join-Path $nested 'fake.txt'), [byte[]](0, 1, 2, 3, 109, 116, 116, 112, 114, 111, 111, 102))
[IO.File]::WriteAllText((Join-Path $fixture.FullName 'other.txt'), 'unrelated')
# Separate search query: the first and last rows have real 60-line sources,
# while the intervening filename-only rows have no source preview.
foreach($i in 0..17){
    $name=('{0:D2}-BDLONGPREVIEW-source.txt' -f $i)
    $body=if($i -eq 0 -or $i -eq 17){
        (@(1..60 | ForEach-Object {
            if($_ -eq 30){'BDCTX-LINE-30 BDLONGPREVIEW'}
            else{'BDCTX-LINE-{0:D2}' -f $_}
        }) -join "`r`n")
    }else{'unrelated text'}
    [IO.File]::WriteAllText((Join-Path $deep.FullName $name),$body)
}
$rootApp = @(Get-ChildItem -LiteralPath $Candidate -Recurse -Filter 'mtt-file-manager.exe' -File)
if ($rootApp.Count -ne 1) { throw 'Expected exactly one built MTT app.' }
$exe = $rootApp[0].FullName
if (Get-Service -Name MTTFileManagerSearch -ErrorAction SilentlyContinue) {
    throw 'This test proves no-service search fallback, not an installed service.'
}
$state = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager\state\app_state.db'
if (Test-Path $state) { throw 'Expected a blank runner profile.' }
$env:MTT_FIXTURE_STATE = $state
$env:MTT_FIXTURE_TAG_PATH = (Join-Path $fixture.FullName 'other.txt').ToLowerInvariant()
@'
import json, os, sqlite3
from pathlib import Path
p=Path(os.environ["MTT_FIXTURE_STATE"])
p.parent.mkdir(parents=True,exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute("CREATE TABLE user_preferences (key TEXT PRIMARY KEY, value TEXT)")
    db.executemany("INSERT INTO user_preferences VALUES (?,?)", [
        ("language","ko-KR"),("theme_mode","light"),("view_mode","list"),
        ("interface_scale","1"),("list_stripes_enabled","false"),
        ("dual_panel_enabled","false"),("minimize_to_tray","false"),("hover_preview","true"),
        ("window_is_maximized","false"),("window_width","1100"),("window_height","700"),
        # A legacy preference must not be interpreted as content mode.
        ("local_search_include_subfolders","false"),
        # A real pre-existing tag and assignment should be inert but preserved.
        ("show_tags","true"),("active_tag_filter","9001"),
        ("sort_mode",'column:"Tags"'),("group_mode",'column:"Tags"'),
    ])
    def columns(names):
        return {"columns":[{"id":name,"visible":True,"width":300.0 if name=="Name" else 160.0} for name in names]}
    layouts={"files":columns(["Name","Tags","Date","Type","Size"]),"computer":columns(["Name","TotalSpace","FreeSpace"]),"recycle_bin":columns(["Name","Date","Type","Size"])}
    db.execute("INSERT INTO user_preferences VALUES ('list_columns',?)",(json.dumps(layouts),))
    db.execute("CREATE TABLE file_tags (id INTEGER PRIMARY KEY AUTOINCREMENT,name TEXT NOT NULL COLLATE NOCASE UNIQUE,color TEXT NOT NULL,position INTEGER NOT NULL DEFAULT 0,parent_id INTEGER)")
    db.execute("CREATE TABLE file_tag_assignments (file_path TEXT NOT NULL COLLATE NOCASE,tag_id INTEGER NOT NULL,PRIMARY KEY(file_path,tag_id), FOREIGN KEY(tag_id) REFERENCES file_tags(id) ON DELETE CASCADE)")
    db.execute("INSERT INTO file_tags (id,name,color,position) VALUES(9001,'MTT-legacy-tag-fixture','blue',0)")
    db.execute("INSERT INTO file_tag_assignments VALUES (?,9001)",(os.environ["MTT_FIXTURE_TAG_PATH"],))
'@ | python -
if ($LASTEXITCODE) { throw 'Failed to seed fixture profile.' }
$out = New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE 'local-search-ui-captures') -Force
$ws = New-Object -ComObject WScript.Shell

function Capture-Window {
    param([IntPtr]$Handle,[string]$Name,[switch]$KeepPointer)
    # The source previews and no-hover captures must keep the actual row under
    # the mouse. For other captures, nudge the app to flush the last WGPU frame.
    if (-not $KeepPointer) {
        $null = [LocalSearchCapture]::PostAppMove($Handle,8,40)
        Start-Sleep -Milliseconds 800
        $null = [LocalSearchCapture]::PostAppMove($Handle,9,41)
        Start-Sleep -Milliseconds 1400
    }
    $null = [LocalSearchCapture]::DwmFlush()
    $rect = New-Object LocalSearchCapture+Rect
    if (-not [LocalSearchCapture]::GetWindowRect($Handle,[ref]$rect)) { throw 'Missing app bounds.' }
    $width = $rect.Right - $rect.Left
    $height = $rect.Bottom - $rect.Top
    $image = [Drawing.Bitmap]::new($width,$height)
    $graphics = [Drawing.Graphics]::FromImage($image)
    try {
        $fromWindow = $false
        if ([LocalSearchCapture]::GetForegroundWindow() -eq $Handle) {
            # Copy only the visible client pixels of the verified synthetic app.
            $screen = [Windows.Forms.Screen]::FromHandle($Handle).Bounds
            $visible = [Drawing.Rectangle]::Intersect($screen,
                [Drawing.Rectangle]::FromLTRB($rect.Left,$rect.Top,$rect.Right,$rect.Bottom))
            $graphics.CopyFromScreen($visible.Left,$visible.Top,$visible.Left-$rect.Left,$visible.Top-$rect.Top,$visible.Size)
        } else {
            # Occlusion by the hosted image must never leak another window.
            $dc = $graphics.GetHdc()
            try { $fromWindow = [LocalSearchCapture]::PrintWindow($Handle,$dc,2) }
            finally { $graphics.ReleaseHdc($dc) }
            if (-not $fromWindow) { throw "PrintWindow failed for $Name." }
        }
        $colors = New-Object 'System.Collections.Generic.HashSet[int]'
        for ($x=25;$x -lt $width-20;$x+=13) {
            for ($y=25;$y -lt $height-20;$y+=13) {
                $null = $colors.Add($image.GetPixel($x,$y).ToArgb())
            }
        }
        if ($colors.Count -lt 10) { throw "No rendered app content in $Name." }
        $image.Save((Join-Path $out.FullName ($Name + '.png')), [Drawing.Imaging.ImageFormat]::Png)
        Write-Host "Captured $Name at ${width}x${height}, offscreen=$fromWindow, sampled colors=$($colors.Count)."
    } finally { $graphics.Dispose(); $image.Dispose() }
}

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
        $element = Find-Element $root $Label
        if ($element -and -not $element.Current.IsOffscreen) { return $element }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::UtcNow -lt $until)
    throw "Expected visible UI element '$Label'."
}
function Move-ToRow([IntPtr]$Handle,[string]$Name,[switch]$Metadata,[switch]$ReturnBounds) {
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) { throw 'MTT lost focus; refusing pointer move.' }
    $row = Wait-Visible $Handle $Name
    $b = $row.Current.BoundingRectangle
    if ($b.IsEmpty -or $row.Current.IsOffscreen) { throw "Row '$Name' is not visible." }
    $window=New-Object LocalSearchCapture+Rect
    if(-not [LocalSearchCapture]::GetWindowRect($Handle,[ref]$window)){throw 'No real app bounds'}
    $x = if($Metadata){[int]([Math]::Min(($b.Left+$b.Width*0.75),$window.Right-35))}else{[int]($b.Left + [Math]::Min(70,$b.Width/2))}
    $y = [int]($b.Top + $b.Height/2)
    $null = [LocalSearchCapture]::SetCursorPos($x,$y)
    Start-Sleep -Milliseconds 1000
    if($ReturnBounds){return $b}
}
function Assert-NoFilePopup([IntPtr]$Handle) {
    $root = [Windows.Automation.AutomationElement]::FromHandle($Handle)
    foreach ($label in @('수정한 날짜:','만든 날짜:','2행 · 일치하는 행 1개','3행 · 일치하는 행 1개','30행 · 일치하는 행 1개')) {
        $element = Find-Element $root $label
        if ($element -and -not $element.Current.IsOffscreen) {
            throw "Unexpected file hover popup: '$label'"
        }
    }
}
function Assert-SourceContext([IntPtr]$Handle,[string]$Heading,[string]$Before,[string]$Match,[string]$After) {
    $null = Wait-Visible $Handle $Heading 4
    $root = [Windows.Automation.AutomationElement]::FromHandle($Handle)
    $names = @($root.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition) |
        Where-Object { -not $_.Current.IsOffscreen } | ForEach-Object { $_.Current.Name })
    foreach ($needle in @($Before,$Match,$After)) {
        if (-not ($names | Where-Object { $_ -and $_.Contains($needle) })) {
            throw "Missing actual source preview text '$needle': $($names -join ' | ')"
        }
    }
    Write-Host "Verified actual row hover: $Heading / $Before / $Match / $After"
}
function Assert-LongSourcePlacement([IntPtr]$Handle,[string]$RowName,[bool]$Above,$RowBounds) {
    $heading=Wait-Visible $Handle '30행 · 일치하는 행 1개' 4
    $root=[Windows.Automation.AutomationElement]::FromHandle($Handle)
    $lines=@($root.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition) |
        Where-Object { -not $_.Current.IsOffscreen -and -not $_.Current.BoundingRectangle.IsEmpty -and $_.Current.Name -match 'BDCTX-LINE-[0-9]{2}' })
    $numbers=@($lines | ForEach-Object { [int]([regex]::Match($_.Current.Name,'BDCTX-LINE-([0-9]{2})').Groups[1].Value) } | Sort-Object -Unique)
    if($numbers.Count -le 11 -or $numbers.Count -gt 30 -or $numbers -notcontains 30){throw "Expected more than the old 11 lines (at most 30) and the real match, got $($numbers -join ',')"}
    for($i=1;$i -lt $numbers.Count;$i++){if($numbers[$i] -ne $numbers[$i-1]+1){throw 'Actual context lines not consecutive'}}
    # The popup repeats the filename as its heading, so use the verified row
    # bounds sampled before hover rather than looking up that ambiguous name.
    $b=$RowBounds
    $boxes=@($heading.Current.BoundingRectangle)+@($lines | ForEach-Object {$_.Current.BoundingRectangle})
    $top=($boxes | Measure-Object Top -Minimum).Minimum
    $bottom=($boxes | Measure-Object Bottom -Maximum).Maximum
    $window=New-Object LocalSearchCapture+Rect
    if(-not [LocalSearchCapture]::GetWindowRect($Handle,[ref]$window)){throw 'No real app bounds'}
    if($top -lt $window.Top-1 -or $bottom -gt $window.Bottom+1){throw 'Source preview exceeds actual window'}
    if(($Above -and $bottom -gt $b.Top+1) -or (-not $Above -and $top -lt $b.Bottom-1)){throw 'Source preview covers its hovered row or uses the wrong vertical side'}
    $proof=[ordered]@{Row=$RowName;Above=$Above;Top=$top;Bottom=$bottom;RowTop=$b.Top;RowBottom=$b.Bottom;LineCount=$numbers.Count;First=$numbers[0];Last=$numbers[-1];Match=30}
    Write-Host ($proof | ConvertTo-Json -Compress)
    $proof | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $out.FullName "$RowName-preview-geometry.json") -Encoding UTF8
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
function Assert-ControlHidden([IntPtr]$Handle,[string]$Label) {
    $window = [Windows.Automation.AutomationElement]::FromHandle($Handle)
    $el = Find-Element $window $Label
    if ($el -and -not $el.Current.IsOffscreen) { throw "Unexpected visible control: $Label" }
}

function Assert-NoTagControls([IntPtr]$Handle, [string]$Surface) {
    $root = [Windows.Automation.AutomationElement]::FromHandle($Handle)
    foreach ($element in $root.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition)) {
        $name = $element.Current.Name
        $bounds = $element.Current.BoundingRectangle
        if (-not $element.Current.IsOffscreen -and -not $bounds.IsEmpty -and
           ($name -match '^(태그|태그:|태그 관리[. …]*|태그 추가|태그 필터 지우기|사이드바에 태그 표시|Tags?|Manage Tags[. …]*|MTT-legacy-tag-fixture)$')) {
            throw "Unexpected custom tag control '$name' on $Surface."
        }
    }
    Write-Host "No reachable custom tag control on $Surface."
}
function Send-AppKeys([IntPtr]$Handle,[string]$Keys) {
    if ([LocalSearchCapture]::GetForegroundWindow() -ne $Handle) { throw 'MTT lost focus; refusing to send keystrokes.' }
    [Windows.Forms.SendKeys]::SendWait($Keys)
}
$folderLabel = '파일·폴더 이름 검색 (하위 폴더 포함). 클릭하면 내용 검색으로 전환합니다.'
$documentLabel = '파일 이름 또는 텍스트 내용 검색 (하위 폴더 포함, 텍스트 파일 최대 8MiB). 클릭하면 이름 검색으로 전환합니다.'
$app = Start-Process -FilePath $exe -ArgumentList @('--open-folder', ('"{0}"' -f $fixture.FullName)) -WorkingDirectory (Split-Path $exe) -PassThru
try {
    $hwnd = [IntPtr]::Zero
    for ($attempt=0;$attempt -lt 45;$attempt++) {
        $app.Refresh()
        if ($app.HasExited) { throw "Application exited: $($app.ExitCode)" }
        $hwnd = [LocalSearchCapture]::FindVisibleMainWindow([uint32]$app.Id)
        if ($hwnd -ne [IntPtr]::Zero) { break }
        Start-Sleep -Seconds 1
    }
    if ($hwnd -eq [IntPtr]::Zero) { throw 'No visible MTT app window.' }
    if (-not [LocalSearchCapture]::Title($hwnd).Contains('BD Explorer')) {
        throw 'The actual candidate window title does not show BD Explorer.'
    }
    $null = [LocalSearchCapture]::ShowWindowAsync($hwnd,3)
    Ensure-Foreground $hwnd $app.Id
    $folder = Wait-Visible $hwnd $folderLabel
    Start-Sleep -Milliseconds 850
    Assert-NoTagControls $hwnd 'main file list with legacy tag fixture'
    Assert-ControlHidden $hwnd '정렬 및 그룹화'
    Assert-ControlHidden $hwnd '명령 팔레트'
    Capture-Window $hwnd 'legacy-tags-hidden-main'
    Move-ToRow $hwnd 'other.txt'
    Assert-NoFilePopup $hwnd
    Capture-Window $hwnd 'normal-file-hover-no-popup' -KeepPointer
    Input-Search $hwnd $folder 'mttproof'
    $null = Wait-Visible $hwnd '항목 1개'
    Capture-Window $hwnd 'folder-name-recursive'
    Move-ToRow $hwnd 'mttproof-name.txt'
    Assert-NoFilePopup $hwnd
    Capture-Window $hwnd 'filename-search-hover-no-popup' -KeepPointer
    Write-Host 'Folder mode returned exactly one deep filename match.'

    $folder = Wait-Visible $hwnd $folderLabel
    Click-Element $folder $hwnd
    $document = Wait-Visible $hwnd $documentLabel
    $null = Wait-Visible $hwnd '4개 항목'
    Start-Sleep -Milliseconds 750
    $null = Wait-Visible $hwnd '4개 항목' 3
    Capture-Window $hwnd 'document-content-recursive'
    Write-Host 'Document mode preserved query and returned filename + PHP, CP949 ASP and UTF16 VBS content matches.'

    # Search Korean text copied as UTF-16 clipboard text; ASCII-only matching
    # would not prove content decoding of the legacy CP949 and UTF-16 fixtures.
    Input-Search $hwnd $document '레거시한글'
    $null = Wait-Visible $hwnd '항목 1개'
    Start-Sleep -Milliseconds 750
    $null = Wait-Visible $hwnd '항목 1개' 3
    Capture-Window $hwnd 'cp949-korean-content'
    Move-ToRow $hwnd 'legacy.asp'
    Assert-SourceContext $hwnd '2행 · 일치하는 행 1개' 'CP949-BEFORE' '레거시한글' 'CP949-AFTER'
    Capture-Window $hwnd 'cp949-source-hover' -KeepPointer
    Input-Search $hwnd $document '유니코드한글'
    $null = Wait-Visible $hwnd '항목 1개'
    Start-Sleep -Milliseconds 750
    $null = Wait-Visible $hwnd '항목 1개' 3
    Capture-Window $hwnd 'utf16-korean-content'
    Move-ToRow $hwnd 'module.vbs'
    Assert-SourceContext $hwnd '3행 · 일치하는 행 1개' 'UTF16-BEFORE' '유니코드한글' 'UTF16-AFTER'
    Capture-Window $hwnd 'utf16-source-hover' -KeepPointer
    Input-Search $hwnd $document 'mttproof'
    $null = Wait-Visible $hwnd '4개 항목'
    Move-ToRow $hwnd 'mttproof-name.txt'
    Assert-NoFilePopup $hwnd
    Capture-Window $hwnd 'document-name-only-hover-no-popup' -KeepPointer
    Write-Host 'Korean-only CP949 and UTF16 queries returned exactly one unique content match each.'

    Input-Search $hwnd $document 'BDLONGPREVIEW'
    $null=Wait-Visible $hwnd '18개 항목'
    Start-Sleep -Milliseconds 750
    $positions=@(foreach($name in @('00-BDLONGPREVIEW-source.txt','17-BDLONGPREVIEW-source.txt')){
        $row=Wait-Visible $hwnd $name
        [pscustomobject]@{Name=$name;Y=$row.Current.BoundingRectangle.Top}
    }) | Sort-Object Y
    if($positions[1].Y-$positions[0].Y -lt 250){throw 'Expected long source results on opposite ends of the visible list'}
    $topName=$positions[0].Name;$bottomName=$positions[1].Name
    $topBounds=Move-ToRow $hwnd $topName -Metadata -ReturnBounds
    Assert-LongSourcePlacement $hwnd $topName $false $topBounds
    Capture-Window $hwnd '30-context-preview-below-metadata-column' -KeepPointer
    $bottomBounds=Move-ToRow $hwnd $bottomName -Metadata -ReturnBounds
    Assert-LongSourcePlacement $hwnd $bottomName $true $bottomBounds
    Capture-Window $hwnd '30-context-preview-above-metadata-column' -KeepPointer
    Move-ToRow $hwnd '01-BDLONGPREVIEW-source.txt' -Metadata
    Assert-NoFilePopup $hwnd
    Capture-Window $hwnd 'mixed-name-only-row-no-preview' -KeepPointer
    Input-Search $hwnd $document 'mttproof'
    $null=Wait-Visible $hwnd '4개 항목'

    Click-Element $document $hwnd
    $folder = Wait-Visible $hwnd $folderLabel
    $null = Wait-Visible $hwnd '항목 1개'
    Write-Host 'Switching back removed content-only rows while preserving query.'

    Click-Element $folder $hwnd
    $document = Wait-Visible $hwnd $documentLabel
    Input-Search $hwnd $document 'zzunmatchedzz'
    $null = Wait-Visible $hwnd '0개 항목'
    Start-Sleep -Seconds 1
    $null = Wait-Visible $hwnd '0개 항목' 3
    Capture-Window $hwnd 'replacement-query-empty'
    Write-Host 'New query superseded earlier search results.'

    # Verify the retired controls are absent in the candidate UI.
    Send-AppKeys $hwnd '{ESC}'
    Start-Sleep -Milliseconds 800
    Send-AppKeys $hwnd '^,'
    $null = Wait-Visible $hwnd '모양'
    $null = Wait-Visible $hwnd '자동 파일 정리'
    Assert-NoTagControls $hwnd 'settings navigation'
    Assert-ControlHidden $hwnd '부드러운 스크롤'
    Capture-Window $hwnd 'legacy-tags-hidden-settings'
    Send-AppKeys $hwnd '{ESC}'
    Start-Sleep -Milliseconds 650
    Send-AppKeys $hwnd '^+p'
    Start-Sleep -Milliseconds 650
    Assert-ControlHidden $hwnd '명령 팔레트'
    Capture-Window $hwnd 'command-palette-disabled'
    Send-AppKeys $hwnd '^+f'
    $filters = Wait-Visible $hwnd '필터'
    $root = [Windows.Automation.AutomationElement]::FromHandle($hwnd)
    $size = Find-Element $root '최소 크기(MB)'
    if (-not $size -or $size.Current.IsOffscreen) {
        Click-Element $filters $hwnd
    }
    $null = Wait-Visible $hwnd '최소 크기(MB)'
    Assert-NoTagControls $hwnd 'global search advanced filters'
    Capture-Window $hwnd 'legacy-tags-hidden-global-filter'
    Send-AppKeys $hwnd '{ESC}'
    Write-Host 'PASS: legacy tag fixture exposes no custom tag UI in file list, Settings, or Global Search filters; command palette shortcut remains disabled.'
} finally {
    $app.Refresh()
    if (-not $app.HasExited) {
        $null = $app.CloseMainWindow()
        if (-not $app.WaitForExit(10000)) { $app.Kill(); $app.WaitForExit() }
    }
}

# Feature removal must not erase legacy user data. This database is a synthetic
# profile created above on this disposable CI runner only.
@'
import os, sqlite3
with sqlite3.connect(os.environ["MTT_FIXTURE_STATE"]) as db:
    tag = db.execute("SELECT id,name,color FROM file_tags WHERE id=9001").fetchall()
    assignment = db.execute("SELECT file_path,tag_id FROM file_tag_assignments WHERE tag_id=9001").fetchall()
    assert tag == [(9001,"MTT-legacy-tag-fixture","blue")], tag
    assert assignment == [(os.environ["MTT_FIXTURE_TAG_PATH"],9001)], assignment
print("PASS: existing tag definition and assignment unchanged.")
'@ | python -
if ($LASTEXITCODE) { throw 'Legacy tag data was lost or changed.' }
