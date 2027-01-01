# Supplemental actual product proof: a bright, stationary underlying window
# makes thin dark DWM borders detectable, including pixels the ordinary client
# silhouette test intentionally skipped. Reuse the existing native sampler.
param([Parameter(Mandatory=$true)][string]$Candidate,
      [Parameter(Mandatory=$true)][switch]$DisposableCi,
      [Parameter(Mandatory=$true)][ValidatePattern('^[0-9a-fA-F]{64}$')][string]$ExpectedSha256,
      [switch]$ObserveOnly)
$ErrorActionPreference='Stop'
if(-not $DisposableCi -or $env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP -or -not $env:GITHUB_WORKSPACE){throw 'Disposable Windows Actions desktop only.'}
if([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA'){throw 'Run in STA.'}
Add-Type -AssemblyName @('System.Drawing','System.Windows.Forms','UIAutomationClient','UIAutomationTypes')
# Load only the existing sampler's literal C# type, not the other proof's setup
# or actions. No app-specific DLL injection, hooks, or extra Cargo build.
$t=$null;$e=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'opening-animation-smoke.ps1'),[ref]$t,[ref]$e)
if($e.Count){throw 'Existing native sampler parse failed.'}
$literal=@($ast.FindAll({param($node) $node -is [Management.Automation.Language.StringConstantExpressionAst] -and $node.Value.Contains('public sealed class OpenAnimationCapture')},$true))
if($literal.Count -ne 1){throw 'Expected the single existing exact sampler declaration.'}
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition $literal[0].Value
Add-Type -ReferencedAssemblies @('System.Drawing','System.Windows.Forms') @'
using System;
using System.Drawing;
using System.Threading;
using System.Windows.Forms;
using System.Runtime.InteropServices;
public sealed class BorderBackdrop : IDisposable {
    // Windows 11 reports the actual visible frame width in display pixels.
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr hwnd,int attribute,out uint value,int size);
    public static int VisibleFrameThickness(IntPtr hwnd) {uint v;return DwmGetWindowAttribute(hwnd,37,out v,4)==0?(int)v:-1;}
    sealed class Surface : Form {
        public Surface(Rectangle bounds) {FormBorderStyle=FormBorderStyle.None;StartPosition=FormStartPosition.Manual;Bounds=bounds;ShowInTaskbar=false;Text="Synthetic BD motion backdrop";SetStyle(ControlStyles.AllPaintingInWmPaint|ControlStyles.UserPaint|ControlStyles.OptimizedDoubleBuffer,true);}
        protected override void OnPaint(PaintEventArgs e) {
            using(var a=new SolidBrush(Color.FromArgb(222,244,177)))using(var b=new SolidBrush(Color.FromArgb(167,217,253))) {
                for(int x=0;x<ClientSize.Width;x+=64)e.Graphics.FillRectangle((x/64)%2==0?a:b,x,0,64,ClientSize.Height);
            }
        }
    }
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr hwnd,IntPtr after,int x,int y,int cx,int cy,uint flags);
    readonly Thread thread;readonly ManualResetEventSlim ready=new ManualResetEventSlim();Surface window;Exception error;
    public BorderBackdrop(Rectangle bounds) {
        thread=new Thread(()=> {try{SetThreadDpiAwarenessContext(new IntPtr(-4));using(var form=new Surface(bounds)){window=form;form.Shown+=(s,e)=>ready.Set();Application.Run(form);}}catch(Exception ex){error=ex;ready.Set();}});
        thread.SetApartmentState(ApartmentState.STA);thread.IsBackground=true;thread.Start();
        if(!ready.Wait(5000)||error!=null||window==null)throw new InvalidOperationException("Synthetic backdrop unavailable",error);
    }
    public void Raise() {window.Invoke(new Action(()=>{SetWindowPos(window.Handle,IntPtr.Zero,0,0,0,0,3);window.Activate();SetForegroundWindow(window.Handle);}));}
    public void Dispose(){if(window!=null&&!window.IsDisposed)window.BeginInvoke(new Action(window.Close));thread.Join(5000);ready.Dispose();}
}
'@
$null=[OpenAnimationCapture]::SetThreadDpiAwarenessContext([IntPtr](-4))
if(-not [OpenAnimationCapture]::DwmEnabled()){throw 'DWM unavailable.'}
$desktop=[Windows.Forms.Screen]::PrimaryScreen.Bounds
$work=[Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$out=New-Item -ItemType Directory -Path (Join-Path $env:GITHUB_WORKSPACE 'border-opening-proof') -Force
$apps=@(if(Test-Path -LiteralPath $Candidate -PathType Leaf){Get-Item -LiteralPath $Candidate}else{Get-ChildItem -LiteralPath $Candidate -Recurse -File})
$apps=@($apps|Where-Object {$_.Name -in @('BDExplorer.exe','mtt-file-manager.exe')})
if($apps.Count -ne 1){throw 'Expected exactly one candidate executable.'}
$exe=$apps[0].FullName;$hash=(Get-FileHash -LiteralPath $exe).Hash
if($hash -ine $ExpectedSha256){throw 'Candidate hash mismatch.'}
$profile=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager'
$state=Join-Path $profile 'state\app_state.db'
if(Test-Path -LiteralPath $state){throw 'Expected clean disposable profile.'}
$fixture=New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP ('BDBorderFixture-'+[Guid]::NewGuid().ToString('N').Substring(0,8)))
0..3|ForEach-Object {[IO.File]::WriteAllText((Join-Path $fixture.FullName ('OpenProof-{0:D2}.txt' -f $_)),'Synthetic border proof.')}
$env:BD_OPEN_STATE=$state;$env:BD_OPEN_FIXTURE=$fixture.FullName
$seed=@'
import os,sqlite3
from pathlib import Path
p=Path(os.environ["BD_OPEN_STATE"]);p.parent.mkdir(parents=True,exist_ok=True)
with sqlite3.connect(p) as db:
    db.execute("CREATE TABLE user_preferences (key TEXT PRIMARY KEY,value TEXT)")
    db.executemany("INSERT INTO user_preferences VALUES (?,?)",[("language","en"),("theme_mode","dark"),("view_mode","list"),("window_is_maximized","true"),("window_width","800"),("window_height","600"),("minimize_to_tray","true"),("remember_last_workspace","true"),("startup_location","custom"),("startup_custom_path",os.environ["BD_OPEN_FIXTURE"]),("diagnostic_mode","true"),("hover_preview","false"),("show_preview_panel","false")])
'@
$seedPath=Join-Path $env:RUNNER_TEMP ('BDBorderSeed-'+[guid]::NewGuid().ToString('N')+'.py')
[IO.File]::WriteAllText($seedPath,$seed,[Text.UTF8Encoding]::new($false))
try{& python.exe $seedPath;if($LASTEXITCODE){throw 'Fixture seed failed.'}}finally{Remove-Item -LiteralPath $seedPath -Force}
$original=[OpenAnimationCapture]::ReadSettings()
$proof=[ordered]@{CandidateSHA256=$hash;Desktop=@($desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height);Work=@($work.Left,$work.Top,$work.Right,$work.Bottom);ObserveOnly=[bool]$ObserveOnly;Cases=[Collections.Generic.List[object]]::new();Cancellation=$null;Error=$null;SettingsRestored=$false}
$app=$null;$hwnd=[IntPtr]::Zero;$capture=$null;$backdrop=$null
$reference=Join-Path $out.FullName 'sentinel-reference.png'
function Wait-Value([scriptblock]$Check,[string]$Label,[int]$Seconds=20){$sw=[Diagnostics.Stopwatch]::StartNew();do{$v=&$Check;if($v){return $v};Start-Sleep -Milliseconds 50}while($sw.Elapsed.TotalSeconds -lt $Seconds);throw "Timeout: $Label"}
function Save-Shot([string]$Name){[OpenAnimationCapture]::SaveBackground((Join-Path $out.FullName $Name),$desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height)}
function Bounds {
    $b=[OpenAnimationCapture]::Bounds($hwnd);$c=[OpenAnimationCapture]::ClientScreenBounds($hwnd)
    @($b.Left,$b.Top,$b.Right,$b.Bottom,$c.Left,$c.Top,$c.Right,$c.Bottom)
}
function Wait-Row([string]$Name){Wait-Value {try{$r=[Windows.Automation.AutomationElement]::FromHandle($hwnd);$c=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$Name);$v=$r.FindFirst([Windows.Automation.TreeScope]::Descendants,$c);if($v -and -not $v.Current.IsOffscreen -and -not $v.Current.BoundingRectangle.IsEmpty){$v}}catch{}} 'actual fixture row'}
function Copy-Proof {
    $name='OpenProof-00.txt';$row=Wait-Row $name;$r=$row.Current.BoundingRectangle
    if([OpenAnimationCapture]::SelectedRowPixels($hwnd,[int]$r.Left,[int]$r.Top,[int]$r.Width,[int]$r.Height) -ge .8){$name='OpenProof-01.txt';$row=Wait-Row $name;$r=$row.Current.BoundingRectangle}
    if([OpenAnimationCapture]::GetForegroundWindow() -ne $hwnd){throw 'Actual native root lost foreground.'}
    [OpenAnimationCapture]::ClickAt($hwnd,[int]($r.Left+[Math]::Min(50,$r.Width/2)),[int]($r.Top+$r.Height/2))
    $null=Wait-Value {[OpenAnimationCapture]::SelectedRowPixels($hwnd,[int]$r.Left,[int]$r.Top,[int]$r.Width,[int]$r.Height) -ge .8} 'actual selection'
    [Windows.Forms.Clipboard]::SetText('border-copy-sentinel')
    if(-not [OpenAnimationCapture]::CopyKeysReleased()){throw 'Keys still held before Ctrl+C.'}
    [Windows.Forms.SendKeys]::SendWait('^c')
    $null=Wait-Value {try{$files=@([Windows.Forms.Clipboard]::GetFileDropList());$files.Count -eq 1 -and $files[0] -ieq (Join-Path $fixture.FullName $name)}catch{$false}} 'actual singleton CF_HDROP'
    return $true
}
function Hide-Root {
    [OpenAnimationCapture]::QuickClickCaptionX($hwnd)
    if(-not [OpenAnimationCapture]::WaitRawHiddenHeld($hwnd,[uint32]$app.Id)){throw 'Actual native X did not hide and hold exact resident HWND.'}
}
function Bright-Hidden {
    # The artificial background is intentionally foreground only while the app
    # is actually hidden. Never force focus for the restored product.
    $backdrop.Raise()
    $null=Wait-Value {[OpenAnimationCapture]::BackgroundMatch($reference,$desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height) -ge .95} 'bright actual desktop behind hidden root' 8
}
function Open-Case([string]$Mode,[string]$Label,[bool]$Animations,[int]$Dwell,[bool]$AlreadyHidden=$false){
    $stage="bd-cadence-border-$Mode-$Label"
    [OpenAnimationCapture]::ApplySettings([OpenAnimationCapture]::Both($Animations))
    $preGeom=if($AlreadyHidden){$script:cancelGeom}else{Bounds}
    $preThickness=[BorderBackdrop]::VisibleFrameThickness($hwnd)
    if(-not $AlreadyHidden){Save-Shot "$stage-pre-steady.png";Hide-Root}else{Copy-Item -LiteralPath (Join-Path $out.FullName 'cancel-reference-steady.png') -Destination (Join-Path $out.FullName "$stage-pre-steady.png")}
    Bright-Hidden
    Start-Sleep -Milliseconds $Dwell
    $script:capture=[OpenAnimationCapture]::new($out.FullName,$stage,$desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height,$reference)
    $capture.ObserveRoot($app.Id,$hwnd);$capture.ObserveLauncher($app.Id,$exe);$capture.Mark()
    $sw=[Diagnostics.Stopwatch]::StartNew()
    $launcher=Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) -PassThru
    $nativeCall=$sw.Elapsed.TotalMilliseconds
    $native=$capture.WaitCadenceForeground($hwnd,[uint32]$app.Id,$false)
    if($app.HasExited -or [OpenAnimationCapture]::Pid($hwnd) -ne $app.Id -or [OpenAnimationCapture]::GetForegroundWindow() -ne $hwnd){throw 'Same exact root/native foreground failed.'}
    $null=Wait-Row 'OpenProof-00.txt'
    $responds=[OpenAnimationCapture]::Responds($hwnd)
    $null=Wait-Value {$launcher.HasExited} 'secondary handoff exits'
    Start-Sleep -Milliseconds 400
    $r=$capture.Stop($nativeCall);$script:capture=$null
    $geom=Bounds
    if(($preGeom -join ",") -ne ($geom -join ",") -or [OpenAnimationCapture]::IsZoomed($hwnd) -ne ($Mode -eq "max") -or [OpenAnimationCapture]::Hold($hwnd)){throw "Exact pre/post native geometry changed: $stage"}
    $proof.Cases.Add([pscustomobject][ordered]@{Stage=$stage;Mode=$Mode;Animations=$Animations;RequestedDwellMs=$Dwell;Hwnd=$hwnd.ToInt64();Pid=$app.Id;Bounds=$geom;FrameThicknessPx=$preThickness;FinalFrameThicknessPx=[BorderBackdrop]::VisibleFrameThickness($hwnd);NativeFirstUncloakedVisibleMs=$native.FirstUncloakedVisibleMs;NativeReadyMs=$native.NativeReadyMs;Responds=$responds;CopyVerified=(Copy-Proof);Capture=$r})
    if(-not $responds -or $r.BlankChangedFrames -ne 0 -or $r.VisibleRootGeometryChanges -ne 0 -or $r.VisibleRootSamples -lt 1){throw "Existing native motion/core geometry failed: $stage"}
    if($Animations -and $r.CenteredOpeningFrames -lt 1){throw "No actual centered motion sample: $stage"}
    if(-not $Animations -and ($r.CenteredOpeningFrames -ne 0 -or $r.CoherentOpeningFrames -ne 0)){throw "Unexpected motion with OS setting disabled: $stage"}
    $proof|ConvertTo-Json -Depth 12|Set-Content -LiteralPath (Join-Path $out.FullName 'border-opening.json') -Encoding UTF8
}
try {
    $backdrop=[BorderBackdrop]::new($work);$backdrop.Raise();Start-Sleep -Milliseconds 350
    Save-Shot 'sentinel-reference.png'
    [OpenAnimationCapture]::ApplySettings([OpenAnimationCapture]::Both($true))
    $app=Start-Process -FilePath $exe -ArgumentList @('--open-folder',('"{0}"' -f $fixture.FullName)) -WorkingDirectory (Split-Path $exe) -PassThru
    $hwnd=Wait-Value {if($app.HasExited){throw 'Candidate exited'};$h=[OpenAnimationCapture]::Find([uint32]$app.Id,'BD Explorer',$null,$false);if($h -ne [IntPtr]::Zero){$h}} 'visible candidate' 45
    $null=Wait-Row 'OpenProof-00.txt';Start-Sleep -Milliseconds 500
    if([OpenAnimationCapture]::GetDpiForWindow($hwnd) -ne 96 -or -not [OpenAnimationCapture]::NoRedirection($hwnd) -or -not [OpenAnimationCapture]::IsZoomed($hwnd)){throw 'Expected maximized 96-DPI DX12 no-redirection fixture.'}
    $proof['Dpi']=[OpenAnimationCapture]::GetDpiForWindow($hwnd)
    Open-Case 'max' 'on-250' $true 250
    Open-Case 'max' 'on-1500' $true 1500
    [OpenAnimationCapture]::RestoreCaption($hwnd)
    $null=Wait-Value {-not [OpenAnimationCapture]::IsZoomed($hwnd) -and [OpenAnimationCapture]::GetForegroundWindow() -eq $hwnd} 'actual native normal restore'
    [OpenAnimationCapture]::PlaceNormalByCaptionDrag($hwnd,$work.Left,$work.Top,$work.Right,$work.Bottom)
    Start-Sleep -Milliseconds 350
    if(-not [OpenAnimationCapture]::ClientStripsUncovered($hwnd,$work.Left,$work.Top,$work.Right,$work.Bottom)){throw 'Normal root/client edge strips not visible.'}
    Open-Case 'normal' 'on-250' $true 250
    Open-Case 'normal' 'on-1500' $true 1500
    Open-Case 'normal' 'off-250' $false 250
    [OpenAnimationCapture]::ApplySettings([OpenAnimationCapture]::Both($true))
    $script:cancelGeom=Bounds
    Save-Shot 'cancel-reference-steady.png'
    Hide-Root;Bright-Hidden
    $stage='bd-rapid-border-cancel'
    $script:capture=[OpenAnimationCapture]::new($out.FullName,$stage,$desktop.Left,$desktop.Top,$desktop.Width,$desktop.Height,$reference)
    $capture.ObserveRoot($app.Id,$hwnd);$capture.ObserveLauncher($app.Id,$exe);$capture.Mark()
    $sw=[Diagnostics.Stopwatch]::StartNew();$launcher=Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) -PassThru;$callMs=$sw.Elapsed.TotalMilliseconds
    if(-not [OpenAnimationCapture]::WaitRapidForeground($hwnd,[uint32]$app.Id)){throw 'Rapid actual visible foreground unavailable.'}
    $clickMs=$capture.ElapsedSinceMark();$epoch=$capture.MarkEpochMs()
    Hide-Root
    $hiddenMs=$capture.ElapsedSinceMark();Bright-Hidden
    $null=Wait-Value {$launcher.HasExited} 'cancelled secondary handoff exits'
    $null=$capture.StopCycle($callMs);$script:capture=$null
    $proof.Cancellation=[ordered]@{Hwnd=$hwnd.ToInt64();Pid=$app.Id;MarkEpochMs=$epoch;ActualPhysicalXMs=$clickMs;ActualHiddenMs=$hiddenMs}
    Open-Case 'normal' 'after-cancel' $true 0 $true
}catch{$proof.Error=$_.Exception.Message;throw}
finally {
    if($capture){try{$capture.Cancel()}catch{}}
    try{if($app -and -not $app.HasExited){Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue}}finally{
        if($backdrop){$backdrop.Dispose()}
        [OpenAnimationCapture]::ApplySettings($original);$proof.SettingsRestored=$true
        $proof|ConvertTo-Json -Depth 12|Set-Content -LiteralPath (Join-Path $out.FullName 'border-opening.json') -Encoding UTF8
        if(Test-Path (Join-Path $profile 'logs\diagnostic.log')){Copy-Item -LiteralPath (Join-Path $profile 'logs\diagnostic.log') -Destination $out.FullName}
    }
}
& python.exe (Join-Path $PSScriptRoot 'border-opening-audit.py') $out.FullName
if($LASTEXITCODE){throw 'Actual border pixel audit failed.'}
