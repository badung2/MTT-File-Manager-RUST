; Modified in the Korean Windows fork: use local Explorer shortcut icons and guard the privileged search-service lifecycle.
; ==========================================================================
; BD Explorer - Inno Setup Script
; ==========================================================================
; Requires: Inno Setup 6.5+ (https://jrsoftware.org/isinfo.php)
; Build:    installer\build_installer.ps1
; ==========================================================================

#define MyAppName      "BD Explorer"
#define MyInstallDirectory "BD Explorer"
#define LegacyInstallDirectory "MTT File Manager"
#define MyAppVersion   "0.2.18"
#define MyAppPublisher "BD Explorer"
#define MyAppExeName   "BDExplorer.exe"
#define MySearchSvc    "BDExplorerSearchService.exe"
#define RawAppExeName  "mtt-file-manager.exe"
#define RawSearchSvc   "mtt-search-service.exe"
#define MySearchName   "MTTFileManagerSearch"
#define MyAppURL       "https://github.com/badung2/MTT-File-Manager-RUST"

; Source root is the repository root (one level above this .iss file)
#define SrcRoot        ".."
#ifndef BuildOutputDir
  #define BuildOutputDir AddBackslash(SourcePath) + SrcRoot + "\target\release"
#endif
#ifndef ArgusBundleDir
  #error "Stage the pinned Argus binary and matching source before compiling this installer."
#endif
#ifdef NoOnlineUpdates
  #define InstallerSuffix "-no-update"
#else
  #define InstallerSuffix ""
#endif
#define MyAppExeHash   GetSHA256OfFile(AddBackslash(BuildOutputDir) + RawAppExeName)
#define MySearchSvcHash GetSHA256OfFile(AddBackslash(BuildOutputDir) + RawSearchSvc)
#define ServiceGuardHash GetSHA256OfFile(AddBackslash(SourcePath) + "search_service_guard.ps1")

[Setup]
AppId={{E3A9F1B2-7C4D-4E5F-8A1B-2C3D4E5F6A7B}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}
; AppId and settings/cache identifiers stay unchanged; the one protected old
; path is migrated before its exact owned files are removed.
DefaultDirName={autopf}\{#MyInstallDirectory}
UsePreviousAppDir=no
DefaultGroupName={#MyAppName}
UsePreviousGroup=no
UninstallDisplayName={#MyAppName}
VersionInfoCompany={#MyAppPublisher}
VersionInfoProductName={#MyAppName}
VersionInfoDescription={#MyAppName} Setup
AllowNoIcons=yes
; Output installer to installer\output\
OutputDir={#SrcRoot}\installer\output
OutputBaseFilename=BD-Explorer-Setup-{#MyAppVersion}{#InstallerSuffix}
SetupIconFile={#SrcRoot}\appicon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
Compression=lzma2/ultra
; Non-solid packing kept Deep Instinct from flagging the 0.2.14 installer.
SolidCompression=no
LZMAUseSeparateProcess=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
PrivilegesRequired=admin
SetupLogging=yes
MinVersion=10.0
DisableProgramGroupPage=yes
DisableDirPage=yes
; The dedicated protected-service guard handles this exact service before copying.
CloseApplicationsFilterExcludes={#MySearchSvc},{#RawSearchSvc}

[Languages]
Name: "english";    MessagesFile: "compiler:Default.isl"
Name: "korean";     MessagesFile: "compiler:Languages\Korean.isl"
Name: "portuguese";  MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"
Name: "chinese";     MessagesFile: "languages\ChineseSimplified.isl"
Name: "russian";     MessagesFile: "languages\Russian.isl"
Name: "greek";       MessagesFile: "languages\Greek.isl"

[Tasks]
Name: "desktopicon";  Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[InstallDelete]
; Remove the retired integrated updater from older installations.
Type: files; Name: "{app}\mtt-updater.exe"
; Remove obsolete modern-menu artifacts from older installations.
Type: files; Name: "{app}\mtt_explorer_command.dll"
Type: files; Name: "{app}\mtt-file-manager.identity.msix"
Type: files; Name: "{app}\unregister_sparse_package.ps1"

[Files]
; Main executable
Source: "{#BuildOutputDir}\{#RawAppExeName}"; DestDir: "{app}"; DestName: "{#MyAppExeName}"; Flags: ignoreversion

; The pinned upstream application is a separate executable and license aggregate.
Source: "{#ArgusBundleDir}\Argus.exe"; DestDir: "{app}\argus"; Flags: ignoreversion
Source: "{#ArgusBundleDir}\Argus-0.10.1-source.zip"; DestDir: "{app}\argus"; Flags: ignoreversion
Source: "{#ArgusBundleDir}\Argus-bundle.json"; DestDir: "{app}\argus"; Flags: ignoreversion
Source: "{#ArgusBundleDir}\LICENSE.txt"; DestDir: "{app}\argus"; Flags: ignoreversion
Source: "{#ArgusBundleDir}\THIRD-PARTY-NOTICES.txt"; DestDir: "{app}\argus"; Flags: ignoreversion
Source: "{#SrcRoot}\docs\ARGUS-TAB-CANDIDATE.md"; DestDir: "{app}\argus"; Flags: ignoreversion

; License and notice files
Source: "{#SrcRoot}\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SrcRoot}\NOTICE"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SrcRoot}\THIRD_PARTY_NOTICES.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SrcRoot}\third_party_licenses\*"; DestDir: "{app}\third_party_licenses"; Flags: ignoreversion recursesubdirs

; libmpv-2.dll is not redistributed in this public fork. An existing runtime
; is left intact; new users can obtain the verified upstream DLL separately.
Source: "{#SrcRoot}\installer\VIDEO-RUNTIME.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SrcRoot}\installer\search_service_guard.ps1"; Flags: dontcopy
Source: "{#SrcRoot}\installer\search_service_guard.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SrcRoot}\README.md"; DestDir: "{app}"; Flags: ignoreversion

; Pdfium runtime
Source: "{#BuildOutputDir}\pdfium.dll"; DestDir: "{app}"; Flags: ignoreversion

; Search service
Source: "{#BuildOutputDir}\{#RawSearchSvc}"; DestDir: "{app}"; DestName: "{#MySearchSvc}"; Flags: ignoreversion

; Restore the current folder integration and clean up legacy context-menu entries.
Source: "{#SrcRoot}\installer\cleanup_context_menu.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SrcRoot}\installer\restore_folder_integration.ps1"; DestDir: "{app}"; Flags: ignoreversion

; mpv portable config (scripts, settings)
Source: "{#SrcRoot}\mpv_ui\portable_config\mpv.conf";            DestDir: "{app}\mpv_ui\portable_config"; Flags: ignoreversion
Source: "{#SrcRoot}\mpv_ui\portable_config\input.conf";          DestDir: "{app}\mpv_ui\portable_config"; Flags: ignoreversion
Source: "{#SrcRoot}\mpv_ui\portable_config\scripts\autoload.lua"; DestDir: "{app}\mpv_ui\portable_config\scripts"; Flags: ignoreversion
Source: "{#SrcRoot}\mpv_ui\portable_config\scripts\modernH.lua";  DestDir: "{app}\mpv_ui\portable_config\scripts"; Flags: ignoreversion
Source: "{#SrcRoot}\mpv_ui\portable_config\scripts\vsr.lua";      DestDir: "{app}\mpv_ui\portable_config\scripts"; Flags: ignoreversion
Source: "{#SrcRoot}\mpv_ui\portable_config\script-opts\*";       DestDir: "{app}\mpv_ui\portable_config\script-opts"; Flags: ignoreversion recursesubdirs
Source: "{#SrcRoot}\mpv_ui\portable_config\fonts\*";              DestDir: "{app}\mpv_ui\portable_config\fonts"; Flags: ignoreversion recursesubdirs

[Icons]
Name: "{group}\{#MyAppName}";         Filename: "{app}\{#MyAppExeName}"; WorkingDir: "{app}"; IconFilename: "{win}\explorer.exe"; IconIndex: 0
Name: "{autodesktop}\{#MyAppName}";   Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon; WorkingDir: "{app}"; IconFilename: "{win}\explorer.exe"; IconIndex: 0

[Run]
; Start only if explicitly selected. Shell launch lets Windows evaluate the manifest
; from the original user token instead of failing a normal CreateProcess at elevation.
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; Flags: shellexec postinstall skipifsilent runasoriginaluser unchecked; Check: SearchServiceReady

[UninstallRun]
; Older uninstall logs retain the removed MSIX command. The latest entry with
; this RunOnceId supersedes it without invoking any package or script cleanup.
Filename: "{sys}\cmd.exe"; Parameters: "/d /c exit /b 0"; RunOnceId: "UnregisterMttSparsePackage"; Flags: runhidden waituntilterminated
; Use the app's transactional restoration, including canonical Open backups,
; while the executable is still present. The guard prevents an accumulated entry
; from opening an older application's UI after an upgrade/downgrade.
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File ""{app}\restore_folder_integration.ps1"" -ApplicationPath ""{app}\{#MyAppExeName}"" -ExpectedSha256 ""{#MyAppExeHash}"""; RunOnceId: "RestoreMttFolderIntegration"; Flags: runhidden waituntilterminated
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File ""{app}\cleanup_context_menu.ps1"" -ApplicationPath ""{app}\{#MyAppExeName}"""; RunOnceId: "CleanupMttContextMenu"; Flags: runhidden waituntilterminated
; Suppress older unguarded uninstall commands. The new guard stops and removes
; only the verified product registration in CurUninstallStepChanged.
Filename: "{sys}\cmd.exe"; Parameters: "/d /c exit /b 0"; RunOnceId: "StopSearchService"; Flags: runhidden waituntilterminated
Filename: "{sys}\cmd.exe"; Parameters: "/d /c exit /b 0"; RunOnceId: "UninstallSearchService"; Flags: runhidden waituntilterminated

[Code]
#include "vcredist.iss"

const
  DefaultFolderOpenCommandKey = 'Software\Classes\Folder\shell\open\command';
  DefaultFolderExploreCommandKey = 'Software\Classes\Folder\shell\explore\command';
  ExplorerDelegateExecute = '{11dbb47c-a525-400b-9e80-a54615a090c0}';

function MTTFolderCommand: String;
begin
  Result := '"' + ExpandConstant('{app}\{#MyAppExeName}') + '" --open-folder "%1"';
end;

function MTTWinECommand: String;
begin
  Result := '"' + ExpandConstant('{app}\{#MyAppExeName}') + '"';
end;

#include "win_e_restore.iss"

procedure RestoreExplorerDefaultManagerIfOwned;
var
  CurrentCommand: String;
begin
  if RegQueryStringValue(HKCU, DefaultFolderOpenCommandKey, '', CurrentCommand) and
    (CompareText(CurrentCommand, MTTFolderCommand) = 0) then
  begin
    RegWriteStringValue(HKCU, 'Software\Classes\Folder\shell\open',
      'MultiSelectModel', 'Document');
    RegWriteExpandStringValue(HKCU, DefaultFolderOpenCommandKey, '',
      '%SystemRoot%\Explorer.exe');
    RegWriteStringValue(HKCU, DefaultFolderOpenCommandKey,
      'DelegateExecute', ExplorerDelegateExecute);
  end;

  if RegQueryStringValue(HKCU, DefaultFolderExploreCommandKey, '', CurrentCommand) and
    (CompareText(CurrentCommand, MTTFolderCommand) = 0) then
  begin
    RegWriteDWordValue(HKCU, 'Software\Classes\Folder\shell\explore',
      'LaunchExplorerFlags', $18);
    RegWriteStringValue(HKCU, 'Software\Classes\Folder\shell\explore',
      'MultiSelectModel', 'Document');
    RegWriteStringValue(HKCU, 'Software\Classes\Folder\shell\explore',
      'ProgrammaticAccessOnly', '');
    RegDeleteValue(HKCU, DefaultFolderExploreCommandKey, '');
    RegWriteStringValue(HKCU, DefaultFolderExploreCommandKey,
      'DelegateExecute', ExplorerDelegateExecute);
  end;

  if not RestoreWinEIfOwned then
    Log('Could not restore Win+E completely; remaining recovery data was retained.');
end;

var
  SearchReady: Boolean;

function SearchServiceReady: Boolean;
begin
  Result := SearchReady;
end;

function GetCustomSetupExitCode: Integer;
begin
  if SearchReady then
    Result := 0
  else
    Result := 90;
end;

function IsSecureInstallDirectory: Boolean;
begin
  Result := CompareText(
    ExpandConstant('{app}'),
    ExpandConstant('{autopf}\{#MyInstallDirectory}')) = 0;
end;

function SearchServiceGuardResult(Phase: String; Installed: Boolean): Integer;
var
  GuardPath: String;
  ResultCode: Integer;
begin
  if Installed then
    GuardPath := ExpandConstant('{app}\search_service_guard.ps1')
  else
  begin
    GuardPath := ExpandConstant('{tmp}\search_service_guard.ps1');
    if not FileExists(GuardPath) then
      ExtractTemporaryFile('search_service_guard.ps1');
  end;

  if not FileExists(GuardPath) or
    (CompareText(GetSHA256OfFile(GuardPath), '{#ServiceGuardHash}') <> 0) then
    RaiseException(CustomMessage('SearchServiceGuardError'));

  ResultCode := -1;
  if not ExecAndLogOutput(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + GuardPath +
    '" -Phase ' + Phase + ' -InstallDirectory "' + ExpandConstant('{app}') +
    '" -ExpectedServiceSha256 {#MySearchSvcHash} -ExpectedAppSha256 {#MyAppExeHash}',
    ExpandConstant('{sys}'), SW_HIDE, ewWaitUntilTerminated, ResultCode, nil) then
    RaiseException(CustomMessage('SearchServiceGuardError'));
  Result := ResultCode;
end;

procedure RunSearchServiceGuard(Phase: String; Installed: Boolean);
begin
  if SearchServiceGuardResult(Phase, Installed) <> 0 then
    RaiseException(CustomMessage('SearchServiceGuardError'));
end;

// Restart Manager tries ordinary WM_CLOSE, which normally hides a resident
// window. Finish the application's real exit before that application scan.
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  ExitCode: Integer;
begin
  Result := CheckVCRedistPrerequisite;
  if Result <> '' then
    Exit;
  if not IsSecureInstallDirectory then
  begin
    Result := CustomMessage('SecureInstallDirectoryError');
    Exit;
  end;
  // The previous installation may instead use the exact legacy directory.
  // The guard verifies ownership before touching either executable or service.
  try
    ExitCode := SearchServiceGuardResult('CloseResident', False);
    if (ExitCode = 42) and not WizardSilent then
    begin
      if MsgBox(CustomMessage('ResidentCloseForceQuestion'), mbConfirmation,
        MB_YESNO or MB_DEFBUTTON2) = IDYES then
        ExitCode := SearchServiceGuardResult('CloseResidentForce', False);
    end;
    if ExitCode = 41 then
      Result := CustomMessage('ResidentCloseBusyError')
    else if ExitCode <> 0 then
      Result := CustomMessage('ResidentCloseError');
  except
    Log(GetExceptionMessage);
    Result := CustomMessage('ResidentCloseError');
  end;
end;

// Invoke only the installed binary that this guarded Setup just validated.
function ResidentStartupMaintenance(Flag: String): Boolean;
var
  Binary: String;
  ResultCode: Integer;
begin
  Result := False;
  Binary := ExpandConstant('{app}\{#MyAppExeName}');
  if not IsSecureInstallDirectory or not FileExists(Binary) or
    (CompareText(GetSHA256OfFile(Binary), '{#MyAppExeHash}') <> 0) then
  begin
    Log('Resident login maintenance skipped: installed executable could not be verified.');
    Exit;
  end;
  ResultCode := -1;
  Result := Exec(Binary, Flag, ExpandConstant('{app}'), SW_HIDE,
    ewWaitUntilTerminated, ResultCode) and (ResultCode = 0);
  if not Result then
    Log('Resident login maintenance failed, flag=' + Flag + ', exit=' + IntToStr(ResultCode));
end;

function LegacyMigrationPending: Boolean;
var
  Marker: String;
begin
  Result := RegQueryStringValue(HKLM, 'SOFTWARE\MTT-File-Manager',
    'LegacyMigrationUninstaller', Marker) and (Marker <> '');
end;

function LegacyAppPath: String;
begin
  Result := ExpandConstant('{autopf}\{#LegacyInstallDirectory}\{#RawAppExeName}');
end;

function RepointOwnedLegacyShortcut(ShortcutPath: String): Boolean;
var
  Shell, Shortcut: Variant;
  OldTarget, OldDir, Icon, ExpectedIcon, Args, Description: String;
begin
  Result := True;
  if not FileExists(ShortcutPath) then
    Exit;
  try
    Shell := CreateOleObject('WScript.Shell');
    Shortcut := Shell.CreateShortcut(ShortcutPath);
    OldTarget := Shortcut.TargetPath;
    if CompareText(OldTarget, LegacyAppPath) <> 0 then
      Exit;
    OldDir := Shortcut.WorkingDirectory;
    Args := Shortcut.Arguments;
    Description := Shortcut.Description;
    Icon := Shortcut.IconLocation;
    ExpectedIcon := Icon;
    if (CompareText(Copy(Icon, 1, Length(OldTarget)), OldTarget) = 0) and
      ((Length(Icon) = Length(OldTarget)) or
       (Copy(Icon, Length(OldTarget) + 1, 1) = ',')) then
    begin
      ExpectedIcon := ExpandConstant('{app}\{#MyAppExeName}') +
        Copy(Icon, Length(OldTarget) + 1, Length(Icon));
      Shortcut.IconLocation := ExpectedIcon;
    end;
    Shortcut.TargetPath := ExpandConstant('{app}\{#MyAppExeName}');
    if CompareText(OldDir, ExpandConstant('{autopf}\{#LegacyInstallDirectory}')) = 0 then
    begin
      OldDir := ExpandConstant('{app}');
      Shortcut.WorkingDirectory := OldDir;
    end;
    Shortcut.Save;
    Shortcut := Shell.CreateShortcut(ShortcutPath);
    Result := (CompareText(Shortcut.TargetPath, ExpandConstant('{app}\{#MyAppExeName}')) = 0) and
      (CompareText(Shortcut.WorkingDirectory, OldDir) = 0) and
      (Shortcut.Arguments = Args) and (Shortcut.Description = Description) and
      (CompareText(Shortcut.IconLocation, ExpectedIcon) = 0);
    if not Result then
      Log('Legacy shortcut target/metadata verification failed: ' + ShortcutPath)
    else
      Log('Repointed exact legacy BD Explorer shortcut: ' + ShortcutPath);
  except
    Result := False;
    Log('Cannot safely repoint legacy shortcut; preserving old product files: ' + ShortcutPath);
  end;
end;

// Only known installer-owned legacy labels are removed. A taskbar pin's
// filename is never renamed: repoint its actual shortcut without editing Taskband.
function RemoveOwnedLegacyShortcut(ShortcutPath: String): Boolean;
var
  Shell, Shortcut: Variant;
  TargetPath: String;
begin
  Result := True;
  if not FileExists(ShortcutPath) then
    Exit;
  try
    Shell := CreateOleObject('WScript.Shell');
    Shortcut := Shell.CreateShortcut(ShortcutPath);
    TargetPath := Shortcut.TargetPath;
    if (CompareText(TargetPath, LegacyAppPath) = 0) or
      (CompareText(TargetPath, ExpandConstant('{app}\{#MyAppExeName}')) = 0) then
    begin
      if not DeleteFile(ShortcutPath) then
      begin
        Result := False;
        Log('Could not remove an owned legacy shortcut: ' + ShortcutPath);
      end;
    end
    else
      Log('Legacy shortcut belongs to another application; preserving it: ' + ShortcutPath);
  except
    Result := False;
    Log('Cannot verify legacy shortcut; preserving it: ' + ShortcutPath);
  end;
end;

function RefreshLegacyShortcuts: Boolean;
var
  TaskbarDir: String;
  FindRec: TFindRec;
begin
  Result := True;
  if not LegacyMigrationPending then
    Exit;
  if not RepointOwnedLegacyShortcut(ExpandConstant('{autoprograms}\BD Explorer\BD Explorer.lnk')) then
    Result := False;
  if not RepointOwnedLegacyShortcut(ExpandConstant('{userprograms}\BD Explorer\BD Explorer.lnk')) then
    Result := False;
  if not RepointOwnedLegacyShortcut(ExpandConstant('{autodesktop}\BD Explorer.lnk')) then
    Result := False;
  if not RepointOwnedLegacyShortcut(ExpandConstant('{userdesktop}\BD Explorer.lnk')) then
    Result := False;
  TaskbarDir := ExpandConstant('{userappdata}\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar');
  if FindFirst(TaskbarDir + '\*.lnk', FindRec) then
  begin
    try
      repeat
        if ((FindRec.Attributes and FILE_ATTRIBUTE_DIRECTORY) = 0) and
          not RepointOwnedLegacyShortcut(TaskbarDir + '\' + FindRec.Name) then
          Result := False;
      until not FindNext(FindRec);
    finally
      FindClose(FindRec);
    end;
  end;
  if Result then
  begin
    if not RemoveOwnedLegacyShortcut(ExpandConstant('{autoprograms}\MTT File Manager\MTT File Manager.lnk')) then Result := False;
    if not RemoveOwnedLegacyShortcut(ExpandConstant('{userprograms}\MTT File Manager\MTT File Manager.lnk')) then Result := False;
    if not RemoveOwnedLegacyShortcut(ExpandConstant('{autodesktop}\MTT File Manager.lnk')) then Result := False;
    if not RemoveOwnedLegacyShortcut(ExpandConstant('{userdesktop}\MTT File Manager.lnk')) then Result := False;
    RemoveDir(ExpandConstant('{autoprograms}\MTT File Manager'));
    RemoveDir(ExpandConstant('{userprograms}\MTT File Manager'));
  end;
end;

// Before Inno Setup copies any files, stop the running service so that:
//   1. The .exe is not locked and can be replaced.
//   2. The service cannot be killed mid-write leaving .bin.tmp on disk.
// The search index cache is retained across upgrades.
procedure CurStepChanged(CurStep: TSetupStep);
var
  ResidentReady, ShellReady, ShortcutReady: Boolean;
begin
  if CurStep = ssInstall then
  begin
    if not IsSecureInstallDirectory then
      RaiseException(CustomMessage('SecureInstallDirectoryError'));

    RunSearchServiceGuard('Prepare', False);
  end;

  // Persist the language selected during installation so the app can
  // start in the same language on first launch. The app reads this key
  // from HKLM (read-only, no admin required) and persists it to SQLite.
  // Cleanup happens in CurUninstallStepChanged.
  if CurStep = ssPostInstall then
  begin
    try
      RunSearchServiceGuard('Start', False);
      SearchReady := True;
    except
      Log(GetExceptionMessage);
      SuppressibleMsgBox(CustomMessage('SearchServiceGuardError'), mbError, MB_OK, IDOK);
      Exit;
    end;
    if ActiveLanguage = 'korean' then
      RegWriteStringValue(HKLM, 'SOFTWARE\MTT-File-Manager', 'InstallerLanguage', 'ko-KR')
    else if ActiveLanguage = 'english' then
      RegWriteStringValue(HKLM, 'SOFTWARE\MTT-File-Manager', 'InstallerLanguage', 'en')
    else if ActiveLanguage = 'portuguese' then
      RegWriteStringValue(HKLM, 'SOFTWARE\MTT-File-Manager', 'InstallerLanguage', 'pt-BR')
    else if ActiveLanguage = 'chinese' then
      RegWriteStringValue(HKLM, 'SOFTWARE\MTT-File-Manager', 'InstallerLanguage', 'zh-CN')
    else if ActiveLanguage = 'russian' then
      RegWriteStringValue(HKLM, 'SOFTWARE\MTT-File-Manager', 'InstallerLanguage', 'ru')
    else if ActiveLanguage = 'greek' then
      RegWriteStringValue(HKLM, 'SOFTWARE\MTT-File-Manager', 'InstallerLanguage', 'el');
    RegWriteStringValue(HKLM, 'SOFTWARE\MTT-File-Manager', 'InstallGeneration',
      GetDateTimeString('yyyy-mm-dd hh:nn:ss.zzz', '-', ':'));
    // The same installed, elevated application reads this user's saved choice.
    // Missing defaults ON; a stored OFF (including legacy defaults) is never overwritten.
    ResidentReady := ResidentStartupMaintenance('--sync-resident-startup');
    if not ResidentReady then
      SuppressibleMsgBox(CustomMessage('ResidentStartupRegistrationError'), mbInformation, MB_OK, IDOK);
    if LegacyMigrationPending then
    begin
      // Never remove the old program while an owned task, shell command or
      // exact current-user shortcut still points at it. Runtime helper owns
      // the transactional registry migration, including saved Explorer backups.
      ShellReady := ResidentStartupMaintenance('--migrate-installed-shell-path');
      ShortcutReady := False;
      if ShellReady then
        ShortcutReady := RefreshLegacyShortcuts;
      try
        if not (ResidentReady and ShellReady and ShortcutReady) then
          RaiseException(CustomMessage('LegacyMigrationError'));
        RunSearchServiceGuard('FinalizeMigration', False);
      except
        SearchReady := False;
        Log(GetExceptionMessage);
        SuppressibleMsgBox(CustomMessage('LegacyMigrationError'), mbError, MB_OK, IDOK);
      end;
    end;
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
  begin
    // Verify the protected installed tree and the service registration
    // without stopping it, before running the elevated resident helper.
    try
      RunSearchServiceGuard('Validate', True);
    except
      Log(GetExceptionMessage);
      SuppressibleMsgBox(CustomMessage('SearchServiceGuardError'), mbError, MB_OK, IDOK);
      Abort;
    end;
    if not ResidentStartupMaintenance('--remove-resident-startup') then
    begin
      // The service is still in its original state on resident ownership failure.
      SuppressibleMsgBox(CustomMessage('ResidentStartupRemovalError'), mbError, MB_OK, IDOK);
      Abort;
    end;
    try
      RunSearchServiceGuard('Uninstall', True);
    except
      Log(GetExceptionMessage);
      // Best effort: the current signed-in account has not been uninstalled.
      // Preserve its saved OFF/ON choice if the later service teardown fails.
      if not ResidentStartupMaintenance('--sync-resident-startup') then
        Log('Could not restore current user resident startup after service removal failed.');
      SuppressibleMsgBox(CustomMessage('SearchServiceGuardError'), mbError, MB_OK, IDOK);
      Abort;
    end;
    RestoreExplorerDefaultManagerIfOwned;
  end;

  if CurUninstallStep = usPostUninstall then
  begin
    // Keep all user settings and search-cache data. A fresh service registration
    // can regenerate its recognized cache files; nothing is recursively erased here.
    RegDeleteValue(HKLM, 'SOFTWARE\MTT-File-Manager', 'InstallerLanguage');
    RegDeleteValue(HKLM, 'SOFTWARE\MTT-File-Manager', 'InstallGeneration');
    RegDeleteKeyIfEmpty(HKLM, 'SOFTWARE\MTT-File-Manager');
  end;
end;

[CustomMessages]
#include "vcredist_messages.iss"
english.InstallSearchService=Installing search service...
english.StartSearchService=Starting search service...
english.SecureInstallDirectoryError=BD Explorer must be installed in its protected Program Files directory.
english.SearchServiceGuardError=Setup could not safely validate or manage the BD Explorer search service. Check the installation directory permissions, existing service registration and Setup log.
english.SearchServiceStopTimeout=The search service did not stop within 30 seconds. Setup was stopped before updating any files.
english.ResidentStartupRegistrationError=Setup could not configure Windows login startup for this administrator. The application is installed; you can retry Always resident in Settings.
english.ResidentStartupRemovalError=Setup could not safely remove BD Explorer login startup. Uninstall was stopped before the executable was removed.
english.ResidentCloseBusyError=BD Explorer is still finishing work. Complete or cancel that work, then retry Setup. No files have been replaced.
english.ResidentCloseError=Setup could not safely close the installed BD Explorer. Exit it in this Windows session and retry. No files have been replaced.
english.ResidentCloseForceQuestion=BD Explorer did not respond to the shutdown request. Forcing it to close can interrupt file operations. Force it to close and continue?
english.LegacyMigrationError=BD Explorer was copied, but the legacy directory migration could not safely finish. The old program files and user data were preserved. Check the Setup log and retry installation.

korean.InstallSearchService=검색 서비스 설치 중...
korean.StartSearchService=검색 서비스 시작 중...
korean.SecureInstallDirectoryError=BD Explorer는 보호된 Program Files 경로에 설치해야 합니다.
korean.SearchServiceGuardError=BD Explorer 검색 서비스의 설치 또는 확인을 안전하게 완료하지 못했습니다. 설치 경로의 권한, 기존 서비스 등록 및 설치 로그를 확인해 주세요.
korean.SearchServiceStopTimeout=검색 서비스가 30초 안에 중지되지 않았습니다. 파일을 변경하기 전에 설치를 중단했습니다.
korean.ResidentStartupRegistrationError=현재 관리자 계정의 Windows 로그인 자동 실행을 설정하지 못했습니다. 프로그램 설치는 완료되었으며 설정의 항상 상주 옵션에서 다시 시도할 수 있습니다.
korean.ResidentStartupRemovalError=BD Explorer의 로그인 자동 실행을 안전하게 제거하지 못했습니다. 실행 파일을 삭제하기 전에 제거를 중단했습니다.
korean.ResidentCloseBusyError=BD Explorer가 작업을 마치는 중입니다. 작업을 완료하거나 취소한 뒤 설치를 다시 시도해 주세요. 설치 파일은 교체되지 않았습니다.
korean.ResidentCloseError=설치된 BD Explorer를 안전하게 종료하지 못했습니다. 이 Windows 세션에서 BD Explorer를 종료한 뒤 다시 시도해 주세요. 설치 파일은 교체되지 않았습니다.
korean.ResidentCloseForceQuestion=BD Explorer가 종료 요청에 응답하지 않았습니다. 강제로 종료하면 진행 중인 파일 작업이 중단될 수 있습니다. 강제 종료한 뒤 설치를 계속할까요?
korean.LegacyMigrationError=BD Explorer 파일은 복사되었지만 이전 설치 경로의 안전한 전환을 완료하지 못했습니다. 기존 프로그램 파일과 사용자 데이터는 보존했습니다. 설치 로그를 확인한 뒤 설치를 다시 시도해 주세요.

portuguese.InstallSearchService=Instalando o serviço de busca...
portuguese.StartSearchService=Iniciando o serviço de busca...
portuguese.SecureInstallDirectoryError=O BD Explorer deve ser instalado na pasta protegida Arquivos de Programas.
portuguese.SearchServiceGuardError=Setup could not safely validate or manage the MTT search service. Check Setup log.
portuguese.SearchServiceStopTimeout=O serviço de busca não foi interrompido em 30 segundos. A instalação foi interrompida antes da atualização dos arquivos.
portuguese.ResidentStartupRegistrationError=Setup could not configure Windows login startup for this administrator. You can retry Always resident in Settings.
portuguese.ResidentStartupRemovalError=Setup could not safely remove BD Explorer login startup. Uninstall was stopped before the executable was removed.

chinese.InstallSearchService=正在安装搜索服务...
chinese.StartSearchService=正在启动搜索服务...
chinese.SecureInstallDirectoryError=BD Explorer 必须安装在受保护的“程序文件”目录中。
chinese.SearchServiceGuardError=Setup could not safely validate or manage the MTT search service. Check Setup log.
chinese.SearchServiceStopTimeout=搜索服务未能在 30 秒内停止。安装程序已停止，尚未更新任何文件。
chinese.ResidentStartupRegistrationError=Setup could not configure Windows login startup for this administrator. You can retry Always resident in Settings.
chinese.ResidentStartupRemovalError=Setup could not safely remove BD Explorer login startup. Uninstall was stopped before the executable was removed.

russian.InstallSearchService=Установка службы поиска...
russian.StartSearchService=Запуск службы поиска...
russian.SecureInstallDirectoryError=BD Explorer необходимо установить в защищённую папку Program Files.
russian.SearchServiceGuardError=Setup could not safely validate or manage the MTT search service. Check Setup log.
russian.SearchServiceStopTimeout=Служба поиска не остановилась за 30 секунд. Установка прервана до обновления файлов.
russian.ResidentStartupRegistrationError=Setup could not configure Windows login startup for this administrator. You can retry Always resident in Settings.
russian.ResidentStartupRemovalError=Setup could not safely remove BD Explorer login startup. Uninstall was stopped before the executable was removed.

greek.InstallSearchService=Εγκατάσταση της υπηρεσίας αναζήτησης...
greek.StartSearchService=Εκκίνηση της υπηρεσίας αναζήτησης...
greek.SecureInstallDirectoryError=Το BD Explorer πρέπει να εγκατασταθεί στον προστατευμένο κατάλογο Program Files.
greek.SearchServiceGuardError=Setup could not safely validate or manage the MTT search service. Check Setup log.
greek.SearchServiceStopTimeout=Η υπηρεσία αναζήτησης δεν σταμάτησε εντός 30 δευτερολέπτων. Η εγκατάσταση διακόπηκε πριν ενημερωθούν αρχεία.
greek.ResidentStartupRegistrationError=Setup could not configure Windows login startup for this administrator. You can retry Always resident in Settings.
greek.ResidentStartupRemovalError=Setup could not safely remove BD Explorer login startup. Uninstall was stopped before the executable was removed.
