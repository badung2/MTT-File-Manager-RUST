# Single disposable test, exact previously built executable; no app code or
# window lifecycle hook is substituted. This is an external HWND experiment,
# not proof that the production X or resident reopen path works this way.
param([Parameter(Mandatory=$true)][string]$Installer,
      [Parameter(Mandatory=$true)][string]$Raw,
      [Parameter(Mandatory=$true)][switch]$DisposableCi)
$ErrorActionPreference='Stop'
if(-not $DisposableCi -or $env:GITHUB_ACTIONS -ne 'true' -or -not $env:RUNNER_TEMP){ throw 'Disposable Windows CI only.' }
if([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA'){throw 'Expected STA.'}
Add-Type -AssemblyName @('System.Drawing','System.Windows.Forms','UIAutomationClient','UIAutomationTypes','WindowsBase')
. (Join-Path $PSScriptRoot 'cloak-diagnostic-pixels.ps1')
Add-Type -ReferencedAssemblies @('System.Drawing','System.Windows.Forms') @'
using System;
using System.Text;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Diagnostics;
using System.Threading;
using System.Runtime.InteropServices;
using System.Windows.Forms;
public sealed class ExternalCloakProbe : IDisposable {
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int L,T,R,B; }
    [StructLayout(LayoutKind.Sequential)] struct Point { public int X,Y; }
    delegate bool EnumProc(IntPtr h,IntPtr p);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p,IntPtr a);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h,StringBuilder t,int n);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h,out uint pid);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h,out Rect r);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h,out Rect r);
    [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h,ref Point p);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h,uint flags);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point p);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h,int show);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h,IntPtr z,int x,int y,int w,int hi,uint flags);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x,int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags,uint dx,uint dy,uint data,UIntPtr info);
    [DllImport("user32.dll")] static extern void keybd_event(byte code,byte scan,uint flags,UIntPtr info);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr d);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string c,string title);
    [DllImport("user32.dll",EntryPoint="GetWindowLongW")] static extern int GetWindowLong(IntPtr h,int index);
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h,int a,ref int v,int n);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h,int a,out int v,int n);
    [DllImport("dwmapi.dll")] public static extern int DwmFlush();
    public static uint Pid(IntPtr h){uint pid;GetWindowThreadProcessId(h,out pid);return pid;}
    public static string Title(IntPtr h){var s=new StringBuilder(256);GetWindowText(h,s,256);return s.ToString();}
    public static int Cloaked(IntPtr h){int v;return DwmGetWindowAttribute(h,14,out v,4)==0?v:-1;}
    public static bool DcompStyle(IntPtr h){return (GetWindowLong(h,-20)&0x00200000)!=0;}
    public static IntPtr FindRoot(uint pid){IntPtr root=IntPtr.Zero;EnumWindows((h,p)=>{string title=Title(h);if(Pid(h)==pid&&IsWindowVisible(h)&&!IsIconic(h)&&Cloaked(h)==0&&(title.Contains("BD Explorer")||title.Contains("MTT File Manager"))){root=h;return false;}return true;},IntPtr.Zero);return root;}
    public static Rectangle Client(IntPtr h){Rect r;Point p=new Point();if(!GetClientRect(h,out r)||!ClientToScreen(h,ref p))throw new InvalidOperationException("Client bounds unavailable");return new Rectangle(p.X,p.Y,r.R-r.L,r.B-r.T);}
    public static Rectangle Window(IntPtr h){Rect r;if(!GetWindowRect(h,out r))throw new InvalidOperationException("Window bounds unavailable");return Rectangle.FromLTRB(r.L,r.T,r.R,r.B);}
    public static void Dpi(){SetThreadDpiAwarenessContext(new IntPtr(-4));}
    public static void Place(IntPtr h,uint pid,Rectangle r){if(Pid(h)!=pid||!IsWindowVisible(h))throw new InvalidOperationException("Wrong root for placement");if(!SetWindowPos(h,IntPtr.Zero,r.X,r.Y,r.Width,r.Height,0x14))throw new InvalidOperationException("Placement failure");}
    public static int SetCloak(IntPtr h,uint pid,bool cloaked){if(Pid(h)!=pid)throw new InvalidOperationException("Wrong root for DWM call");int v=cloaked?1:0;return DwmSetWindowAttribute(h,13,ref v,4);}
    public static void Activate(IntPtr h,uint pid){if(Pid(h)!=pid)throw new InvalidOperationException("Wrong root for activation");BringWindowToTop(h);SetForegroundWindow(h);}
    public static IntPtr Hit(int x,int y){return GetAncestor(WindowFromPoint(new Point{X=x,Y=y}),2);}
    public static bool ClickFixture(IntPtr f,int x,int y){if(Hit(x,y)!=f)return false;if(!SetCursorPos(x,y))return false;mouse_event(2,0,0,0,UIntPtr.Zero);Thread.Sleep(30);mouse_event(4,0,0,0,UIntPtr.Zero);return true;}
    public static void AltTabBegin(){keybd_event(0x12,0,0,UIntPtr.Zero);keybd_event(9,0,0,UIntPtr.Zero);keybd_event(9,0,2,UIntPtr.Zero);}
    public static void AltTabEnd(){keybd_event(0x1B,0,0,UIntPtr.Zero);keybd_event(0x1B,0,2,UIntPtr.Zero);keybd_event(0x12,0,2,UIntPtr.Zero);}
    public static double Background(Rectangle r,string path){using(var b=new Bitmap(r.Width,r.Height,PixelFormat.Format32bppRgb)){using(var g=Graphics.FromImage(b))g.CopyFromScreen(r.Location,System.Drawing.Point.Empty,b.Size);b.Save(path,ImageFormat.Png);var d=b.LockBits(new Rectangle(0,0,b.Width,b.Height),ImageLockMode.ReadOnly,PixelFormat.Format32bppRgb);try{int matches=0;var row=new byte[b.Width*4];for(int y=0;y<b.Height;y++){Marshal.Copy(IntPtr.Add(d.Scan0,y*d.Stride),row,0,row.Length);for(int x=0;x<b.Width;x++){int p=x*4;if(Math.Abs(row[p]-111)<=2&&Math.Abs(row[p+1]-73)<=2&&Math.Abs(row[p+2]-36)<=2)matches++;}}return (double)matches/(b.Width*b.Height);}finally{b.UnlockBits(d);}}}
    Form form; Thread thread; readonly ManualResetEventSlim ready=new ManualResetEventSlim();
    int clicks; IntPtr handle; Exception failure;
    public IntPtr Handle {get{return handle;}} public int Clicks {get{return Interlocked.CompareExchange(ref clicks,0,0);}}
    public ExternalCloakProbe(Rectangle area){thread=new Thread(()=>{try{Dpi();form=new Form();form.FormBorderStyle=FormBorderStyle.None;form.StartPosition=FormStartPosition.Manual;form.Bounds=area;form.BackColor=Color.FromArgb(36,73,111);form.ShowInTaskbar=false;form.MouseDown+=(s,e)=>Interlocked.Increment(ref clicks);form.Shown+=(s,e)=>{handle=form.Handle;ready.Set();};Application.Run(form);}catch(Exception e){failure=e;ready.Set();}});thread.SetApartmentState(ApartmentState.STA);thread.IsBackground=true;thread.Start();if(!ready.Wait(5000)||failure!=null||handle==IntPtr.Zero)throw new InvalidOperationException("Synthetic underlying fixture failed",failure);}
    public void Dispose(){if(form!=null&&!form.IsDisposed){try{form.BeginInvoke(new Action(()=>form.Close()));}catch(InvalidOperationException){}}if(thread!=null)thread.Join(3000);ready.Dispose();}
}
'@
[ExternalCloakProbe]::Dpi()
$out=(New-Item -ItemType Directory -Path 'external-dwm-cloak-proof' -Force).FullName
$trace=Join-Path $out 'result.json'
$result=[ordered]@{source='f0e5e90acee316e0ebffc0d7d52f54a0eb8111bc';sourceRun=53084570962;rawArtifact=18381180183;setupArtifact=18381320035;rawSha=(Get-FileHash $Raw).Hash;setupSha=(Get-FileHash $Installer).Hash;note='External DWM and SW_HIDE control, same exact app root. This is not the product X/IPC route.';arms=@();errors=@()}
function Save-Result { $result | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $trace -Encoding UTF8 }
function Wait-For($Condition,[string]$Stage,[int]$Seconds=12){$w=[Diagnostics.Stopwatch]::StartNew();do{$value=& $Condition;if($value){return $value};Start-Sleep -Milliseconds 80}while($w.Elapsed.TotalSeconds -lt $Seconds);throw "Timeout: $Stage"}
function Marker-Name([string]$Side,[int]$i){if($Side -eq 'old'){return ('OLD-WWWWWWWWWWWWWWW-{0:D2}.txt' -f $i)};return ('NEW-iiiiiiiiiiiiiiiiiiii-{0:D2}.txt' -f $i)}
function Find-Marker([string]$Name){try{$a=[Windows.Automation.AutomationElement]::FromHandle($hwnd);$c=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$Name);$el=$a.FindFirst([Windows.Automation.TreeScope]::Descendants,$c);if($el){return $el}}catch{}}
function Set-Markers([string]$From,[string]$To){foreach($i in 1..5){$a=Join-Path $folder (Marker-Name $From $i);$b=Marker-Name $To $i;Rename-Item -LiteralPath $a -NewName $b}}
function Wait-Markers([string]$Side){$other=if($Side -eq 'old'){'new'}else{'old'};$null=Wait-For { $good=$true;foreach($i in 1..5){$a=Find-Marker (Marker-Name $Side $i);if(-not $a -or $a.Current.IsOffscreen -or (Find-Marker (Marker-Name $other $i))){$good=$false;break}};if($good){$true} } "actual $Side filename rows" 20}
function Process-Sample { $p=Get-Process -Id $app.Id;[ordered]@{cpuMs=$p.TotalProcessorTime.TotalMilliseconds;privateBytes=$p.PrivateMemorySize64;workingSetBytes=$p.WorkingSet64} }
function Read-State([string]$Name){[ordered]@{stage=$Name;root=$hwnd.ToInt64();pid=[ExternalCloakProbe]::Pid($hwnd);rawVisible=[ExternalCloakProbe]::IsWindowVisible($hwnd);cloaked=[ExternalCloakProbe]::Cloaked($hwnd);iconic=[ExternalCloakProbe]::IsIconic($hwnd);geometry=[ExternalCloakProbe]::Client($hwnd).ToString();foreground=[ExternalCloakProbe]::GetForegroundWindow().ToInt64();hit=[ExternalCloakProbe]::Hit($pointX,$pointY).ToInt64();fixtureClicks=$background.Clicks}}
function Taskbar-Observation {
    try{$h=[ExternalCloakProbe]::FindWindow('Shell_TrayWnd',$null);if($h -eq [IntPtr]::Zero){return @{status='no-shell-taskbar'}};$r=[Windows.Automation.AutomationElement]::FromHandle($h);$n=@($r.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition)|Where-Object{$_.Current.Name -match 'BD Explorer|MTT File Manager'}|ForEach-Object{$_.Current.Name});return @{status='observed';matchingNames=$n;note='Taskbar accessible names do not distinguish pinned from running.'}}catch{return @{status='unavailable';error=$_.Exception.Message}}
}
function AltTab-Observation {
    try{[ExternalCloakProbe]::AltTabBegin();Start-Sleep -Milliseconds 450;$switch=[ExternalCloakProbe]::GetForegroundWindow();if($switch -eq $background.Handle -or $switch -eq $hwnd -or $switch -eq [IntPtr]::Zero){return @{status='switcher-not-observable';foreground=$switch.ToInt64()}};$root=[Windows.Automation.AutomationElement]::FromHandle($switch);$matches=@($root.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition)|Where-Object{$_.Current.Name -match 'BD Explorer|MTT File Manager'}|ForEach-Object{$_.Current.Name});return @{status='switcher-window-observed';title=[ExternalCloakProbe]::Title($switch);matchingNames=$matches;note='Accessibility sample only; absence under an unexposed tree is inconclusive.'}}
    catch{return @{status='unavailable';error=$_.Exception.Message}}finally{[ExternalCloakProbe]::AltTabEnd();Start-Sleep -Milliseconds 200}
}
$install=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'MTT File Manager'
$profile=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'MTT-File-Manager'
$app=$null;$hwnd=[IntPtr]::Zero;$background=$null;$sampler=$null
try{
    if((Test-Path $install) -or (Test-Path $profile) -or (Get-Service MTTFileManagerSearch -ErrorAction SilentlyContinue)){throw 'Expected fresh disposable Windows runner without prior installation/profile.'}
    if($result.rawSha -ine 'ad0736b18442ba172ac560d0496b2e4da6a6efcedfd06be54143d6ea1bf908d3' -or $result.setupSha -ine '1671d1f4adf05b50311a1cc85d2960a8da57b59d3dd514bec397426023d3a1b1'){throw 'Immutable executable mismatch.'}
    $setup=Start-Process $Installer -ArgumentList @('/VERYSILENT','/SUPPRESSMSGBOXES','/SP-','/NORESTART','/LANG=english') -PassThru -Wait
    if($setup.ExitCode -ne 0){throw "Setup exit $($setup.ExitCode)"}
    $exe=Join-Path $install 'mtt-file-manager.exe'
    if((Get-FileHash $exe).Hash -cne $result.rawSha){throw 'Installed root does not match raw digest.'}
    $folder=(New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'BD-Cloak-Fixture') -Force).FullName
    foreach($i in 1..5){Set-Content -LiteralPath (Join-Path $folder (Marker-Name 'old' $i)) -Value "synthetic marker $i"}
    $env:BD_CLOAK_FOLDER=$folder;$env:BD_CLOAK_STATE=Join-Path $profile 'state\app_state.db'
    @'
import os,sqlite3
from pathlib import Path
path=Path(os.environ['BD_CLOAK_STATE']);path.parent.mkdir(parents=True,exist_ok=True)
with sqlite3.connect(path) as db:
    db.execute('CREATE TABLE IF NOT EXISTS user_preferences (key TEXT PRIMARY KEY,value TEXT)')
    db.executemany('INSERT OR REPLACE INTO user_preferences VALUES (?,?)',[
      ('language','en'),('theme_mode','dark'),('view_mode','list'),('view_mode_normal','list'),
      ('window_is_maximized','false'),('window_width','850'),('window_height','600'),
      ('minimize_to_tray','true'),('startup_location','custom'),('startup_custom_path',os.environ['BD_CLOAK_FOLDER']),
      ('diagnostic_mode','true'),('show_preview_panel','false'),('dual_panel_enabled','false')])
'@ | & python.exe '-'
    if($LASTEXITCODE){throw 'Isolated preferences could not be seeded.'}
    $workArea=[Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $background=[ExternalCloakProbe]::new($workArea)
    $result.fixtureHwnd=$background.Handle.ToInt64()
    $env:MTT_RESIDENT_HIDDEN_RENDER_1HZ='1'
    $app=Start-Process $exe -WorkingDirectory $install -PassThru
    $hwnd=Wait-For { $w=[ExternalCloakProbe]::FindRoot([uint32]$app.Id);if($w -ne [IntPtr]::Zero){$w} } 'exact app root' 55
    $r=[Drawing.Rectangle]::new($workArea.Left+25,$workArea.Top+25,[Math]::Min(850,$workArea.Width-50),[Math]::Min(600,$workArea.Height-50))
    [ExternalCloakProbe]::Place($hwnd,[uint32]$app.Id,$r)
    [ExternalCloakProbe]::Activate($hwnd,[uint32]$app.Id)
    $null=Wait-For { [ExternalCloakProbe]::GetForegroundWindow() -eq $hwnd } 'actual root foreground' 5
    Wait-Markers 'old';Start-Sleep -Milliseconds 900
    $client=[ExternalCloakProbe]::Client($hwnd);$pointX=$client.X+[int]($client.Width/2);$pointY=$client.Y+[int]($client.Height/2)
    $range=Find-Marker (Marker-Name 'old' 1);$bounds=$range.Current.BoundingRectangle
    $left=[int]($bounds.Left-$client.Left);$top=[int]($bounds.Top-$client.Top);$right=[Math]::Min($client.Width-4,$left+310);$bottom=[Math]::Min($client.Height-44,$top+235)
    $oldRef=Join-Path $out 'actual-old-reference.png';$newRef=Join-Path $out 'actual-new-reference.png'
    [CloakDiagnosticPixels]::SaveReference($hwnd,$oldRef)
    Set-Markers 'old' 'new';Wait-Markers 'new';Start-Sleep -Milliseconds 400
    [CloakDiagnosticPixels]::SaveReference($hwnd,$newRef)
    Set-Markers 'new' 'old';Wait-Markers 'old';Start-Sleep -Milliseconds 400
    $result.rootBefore=Read-State 'visible-positive-control';$result.noRedirectionBitmap=[ExternalCloakProbe]::DcompStyle($hwnd)
    $result.taskbarVisible=Taskbar-Observation
    if(-not $result.noRedirectionBitmap){throw 'Actual root lacks expected DComp no-redirection style.'}
    foreach($armName in @('dwm-cloak','sw-hide-control')){
        $arm=[ordered]@{name=$armName;before=(Read-State 'before');hideResult=$null;samples=@();background=@();error=$null}
        $result.arms+= $arm
        try{
            if($app.HasExited -or [ExternalCloakProbe]::Pid($hwnd) -ne $app.Id){throw 'Actual root disappeared before arm.'}
            $sampler=[CloakDiagnosticPixels]::Start($hwnd,[uint32]$app.Id,$out,$armName,$oldRef,$newRef,$left,$top,$right,$bottom)
            if($armName -eq 'dwm-cloak'){$hr=[ExternalCloakProbe]::SetCloak($hwnd,[uint32]$app.Id,$true);$arm.hideResult=('0x{0:X8}' -f $hr);if($hr -ne 0){throw "DwmSetWindowAttribute cloak failed: $($arm.hideResult)"}}
            else{$null=[ExternalCloakProbe]::ShowWindow($hwnd,0);$arm.hideResult='SW_HIDE requested'}
            Start-Sleep -Milliseconds 350
            $arm.samples+= Read-State 'after-conceal-before-click'
            $arm.background+= @{stage='before-click';fraction=[ExternalCloakProbe]::Background($client,(Join-Path $out "$armName-hidden-before-click.png"))}
            $oldClicks=$background.Clicks
            $arm.fixtureHit=[ExternalCloakProbe]::Hit($pointX,$pointY) -eq $background.Handle
            $arm.physicalClick=[ExternalCloakProbe]::ClickFixture($background.Handle,$pointX,$pointY)
            if($arm.physicalClick){$null=Wait-For { $background.Clicks -gt $oldClicks } 'physical fixture click received' 4}
            $arm.samples+= Read-State 'after-fixture-click'
            $arm.taskbar=Taskbar-Observation
            $arm.altTab=AltTab-Observation
            [ExternalCloakProbe]::SetForegroundWindow($background.Handle)|Out-Null
            $arm.resourcesBefore=Process-Sample;$dwell=[Diagnostics.Stopwatch]::StartNew()
            Set-Markers 'old' 'new'
            Start-Sleep -Milliseconds 3200
            $arm.resourcesAfter=Process-Sample;$arm.dwellMs=$dwell.ElapsedMilliseconds
            $arm.cpuOneLogicalCorePercent=(($arm.resourcesAfter.cpuMs-$arm.resourcesBefore.cpuMs)*100.0/$arm.dwellMs)
            $arm.newMarkersAccessibleWhileConcealed=@(1..5|Where-Object{Find-Marker (Marker-Name 'new' $_)}).Count
            $arm.samples+= Read-State 'before-reveal-after-real-file-changes'
            $arm.background+= @{stage='after-file-change';fraction=[ExternalCloakProbe]::Background($client,(Join-Path $out "$armName-hidden-new-files.png"))}
            # The sampler starts its clock before direct uncloak/ShowWindow.
            $sampler.MarkHidden()
            $sw=[Diagnostics.Stopwatch]::StartNew()
            if($armName -eq 'dwm-cloak'){$hr=[ExternalCloakProbe]::SetCloak($hwnd,[uint32]$app.Id,$false);$arm.uncloakResult=('0x{0:X8}' -f $hr);if($hr -ne 0){throw "Uncloak HRESULT $($arm.uncloakResult)"}}
            else{$null=[ExternalCloakProbe]::ShowWindow($hwnd,5);$arm.uncloakResult='SW_SHOW requested'}
            [ExternalCloakProbe]::Activate($hwnd,[uint32]$app.Id)
            $arm.revealAndActivationCallMs=$sw.Elapsed.TotalMilliseconds
            $null=Wait-For { [ExternalCloakProbe]::IsWindowVisible($hwnd) -and [ExternalCloakProbe]::Cloaked($hwnd) -eq 0 -and [ExternalCloakProbe]::GetForegroundWindow() -eq $hwnd } 'actual visible same root' 8
            Wait-Markers 'new';Start-Sleep -Milliseconds 850
            $arm.pixel=$sampler.Finish();$arm.samples+= Read-State 'visible-new-files'
            [CloakDiagnosticPixels]::SaveReference($hwnd,(Join-Path $out "$armName-final-visible.png"))
            $arm.sameRoot=([ExternalCloakProbe]::Pid($hwnd) -eq $app.Id -and [ExternalCloakProbe]::Client($hwnd) -eq $client -and -not $app.HasExited)
            $arm.fixtureReceivedClick=($background.Clicks -gt $oldClicks)
            $arm.concealedPixelClean=(@($arm.background|Where-Object{$_.fraction -lt .995}).Count -eq 0)
            $arm.revealPixelObserved=($arm.pixel.VisibleFrames -gt 0 -and $arm.pixel.FirstAuthenticMs -ge 0)
        }catch{$arm.error=$_.Exception.Message;Write-Warning "${armName}: $($arm.error)"}
        finally{
            if($sampler){$sampler.Dispose();$sampler=$null}
            if([ExternalCloakProbe]::Pid($hwnd) -eq $app.Id){if([ExternalCloakProbe]::Cloaked($hwnd) -gt 0){$null=[ExternalCloakProbe]::SetCloak($hwnd,[uint32]$app.Id,$false)};$null=[ExternalCloakProbe]::ShowWindow($hwnd,5);[ExternalCloakProbe]::Activate($hwnd,[uint32]$app.Id)}
            Save-Result
        }
        # Fresh same-root positive control before the second arm. Do not retry
        # a rejected DWM operation; the independent external-hide comparison
        # still has value.
        if(Test-Path -LiteralPath (Join-Path $folder (Marker-Name 'new' 1))){Set-Markers 'new' 'old';Wait-Markers 'old';Start-Sleep -Milliseconds 500}
    }
    $result.completedArms=2;Save-Result
    Write-Host ($result | ConvertTo-Json -Depth 4)
} catch {$result.errors+= $_.Exception.Message;Save-Result;throw}
finally{
    if($hwnd -ne [IntPtr]::Zero -and $app -and -not $app.HasExited -and [ExternalCloakProbe]::Pid($hwnd) -eq $app.Id){$null=[ExternalCloakProbe]::SetCloak($hwnd,[uint32]$app.Id,$false);$null=[ExternalCloakProbe]::ShowWindow($hwnd,5);$app.Kill();$app.WaitForExit()}
    if($background){$background.Dispose()}
    $log=Join-Path $profile 'logs\diagnostic.log';if(Test-Path $log){Copy-Item -LiteralPath $log -Destination $out}
    if(Test-Path $install){$u=@(Get-ChildItem -LiteralPath $install -Filter 'unins*.exe' -File);if($u.Count -eq 1){Start-Process $u[0].FullName -ArgumentList @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-') -Wait}}
    Save-Result
}
