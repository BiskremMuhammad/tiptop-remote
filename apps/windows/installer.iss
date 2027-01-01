; One .exe that puts Tiptop on a PC, for this person only and without administrator rights. installer.ps1 builds it.
; Nobody sees a window of Inno Setup. Who opens this file gets ours, `setup\`, which starts the same file once more with /VERYSILENT and /WINDOW, and shows how far
; that is. The uninstaller opens that window too. The app starts this file for its own updates, with /VERYSILENT and no window at all.
; /AFTER=opens, quietly or closed: what Tiptop does afterwards (`updates.rs`). `window`: our window opens it.
#define Name "Tiptop Remote"
#define Exe "Tiptop Remote.exe"
#define Window "Tiptop Window.exe"
#define Id "{0B9B6E0B-5B0E-4C0B-9A0C-5C6A4F8F1D27}"

[Setup]
; Never another one: a new version finds the old one by it.
AppId={{#Id}
AppName={#Name}
AppVersion={#Version}
AppVerName={#Name}
AppPublisher=biskremer
AppPublisherURL=https://tiptop.biskremer.com
AppSupportURL=https://tiptop.biskremer.com/support
VersionInfoVersion={#Version}.{#Build}
PrivilegesRequired=lowest
; What the PC must have is asked below, in our own words.
MinVersion=10.0
; Not "{localappdata}\Tiptop Remote": there are the lists, and removing the app must not touch them.
DefaultDirName={localappdata}\Programs\{#Name}
UsePreviousAppDir=no
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableFinishedPage=yes
; `Close` does it, before the old version is put aside. Inno Setup's own way comes too late for that.
CloseApplications=no
OutputBaseFilename=Tiptop-Setup
SetupIconFile=Tiptop.ico
UninstallDisplayIcon={app}\{#Exe}
UninstallDisplayName={#Name}
Compression=lzma2/max
SolidCompression=yes
; Nothing of it is signed yet. With `-Sign`, installer.ps1 names the command, and then it signs our own programs, the uninstaller and this file.
#ifdef Sign
SignTool=ours
#define Signs "signonce"
#else
#define Signs ""
#endif

[Messages]
SetupAppTitle=Tiptop
SetupWindowTitle=Tiptop
UninstallAppTitle=Tiptop
UninstallAppFullTitle=Tiptop

[Files]
; The first and by itself, so that it is out at once.
Source: "{#Ours}\{#Window}"; DestDir: "{app}"; Flags: ignoreversion {#Signs}
Source: "{#App}\*"; DestDir: "{app}"; Excludes: "\Tiptop Remote.exe,\Tiptop Remote.dll,\tiptop_engine.dll"; Flags: recursesubdirs ignoreversion solidbreak
Source: "{#App}\Tiptop Remote.exe"; DestDir: "{app}"; Flags: ignoreversion {#Signs}
Source: "{#App}\Tiptop Remote.dll"; DestDir: "{app}"; Flags: ignoreversion {#Signs}
Source: "{#App}\tiptop_engine.dll"; DestDir: "{app}"; Flags: ignoreversion {#Signs}

[Icons]
Name: "{userprograms}\{#Name}"; Filename: "{app}\{#Exe}"

[Registry]
; The app writes these itself when it starts with Windows (`LoginItem`). They go with it.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueName: "{#Name}"; ValueType: none; Flags: dontcreatekey uninsdeletevalue
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"; ValueName: "{#Name}"; ValueType: none; Flags: dontcreatekey uninsdeletevalue

[Run]
Filename: "{app}\{#Exe}"; Flags: nowait; Check: Wants('opens')
Filename: "{app}\{#Exe}"; Parameters: "--in-background"; Flags: nowait; Check: Wants('quietly')

[Code]
const
  Family = 'biskremer.TiptopRemote_drsmqkmzvjyq0';
  Entry = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{#Id}_is1';
var
  // The app's folder, and where the version before waits until this one is in.
  Folder, Before: String;
  WasOpen, IsIn, IsStopping: Boolean;
  // Ours, which shows how far it is. 0: none.
  Window: HWND;
  // For the uninstaller: what it and our window call to each other. See `Removing` in setup\Work.cs.
  Signals: String;
  Times: Integer;

function Wants(After: String): Boolean;
begin
  Result := CompareText(ExpandConstant('{param:AFTER|opens}'), After) = 0;
end;

// True: the first of two buttons.
function Says(Title, Words, First, Second: String): Boolean;
var
  Labels: TArrayOfString;
  Buttons: Cardinal;
begin
  Buttons := MB_OK;
  SetArrayLength(Labels, 1);
  Labels[0] := First;
  if Second <> '' then begin
    Buttons := MB_OKCANCEL;
    SetArrayLength(Labels, 2);
    Labels[1] := Second;
  end;
  Result := SuppressibleTaskDialogMsgBox(Title, Words, mbInformation, Buttons, Labels, 0, IDCANCEL) = IDOK;
end;

// Why it doesn't go in, in the words that our window takes. Empty: it does.
function Against: String;
var
  Newest: Cardinal;
begin
  Result := '';
  if not IsX64OS then
    Result := 'arm'
  // 10.0.22000
  else if GetWindowsVersion < $0A0055F0 then
    Result := 'old'
  // The Store's copy has taken over the lists: see `moving.rs`. Two copies would be the same device twice.
  else if FileExists(ExpandConstant('{localappdata}\Packages\') + Family + '\LocalState\Tiptop\moved.sealed') then
    Result := 'other'
  // Whoever still has an old file of ours must not go back to an old version with it.
  else if RegQueryDWordValue(HKCU, Entry, 'Build', Newest) and (Newest > {#Build}) and FileExists(Folder + '\{#Exe}') then
    Result := 'newer';
end;

// It needs .NET Framework 4.7.2, which Windows 11 always has and nearly every Windows 10.
function CanShow: Boolean;
var
  Release: Cardinal;
begin
  Result := RegQueryDWordValue(HKLM, 'SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full', 'Release', Release) and (Release >= 461808);
end;

function InitializeSetup: Boolean;
var
  Why, Options: String;
  Code: Integer;
begin
  Folder := ExpandConstant('{localappdata}\Programs\{#Name}');
  Before := Folder + '.before';
  Window := StrToIntDef(ExpandConstant('{param:WINDOW|0}'), 0);
  Why := Against;
  Result := (Why = '') and WizardSilent;
  if WizardSilent then begin
    // Two at once, by hand and by the app itself, would take each other's folders away.
    if Result and CheckForMutexes('Tiptop-Setup-works') then begin
      Result := False;
      Folder := '';
    end
    else if Result then
      CreateMutex('Tiptop-Setup-works');
    Exit;
  end;
  if Why = '' then Options := '--install "' + ExpandConstant('{srcexe}') + '"' else Options := '--says ' + Why;
  Code := -1;
  if CanShow then begin
    ExtractTemporaryFile('{#Window}');
    // This one waits behind it, and then throws it away.
    if Exec(ExpandConstant('{tmp}\{#Window}'), Options, '', SW_SHOWNORMAL, ewWaitUntilTerminated, Code) and (Code = 0) then Exit;
  end;
  if Why = 'old' then
    Says('Tiptop needs Windows 11', 'This PC has an older one.', 'Close', '')
  else if Why = 'arm' then
    Says('Tiptop doesn’t run here', 'It needs an Intel or AMD processor.', 'Close', '')
  else
    Says('That didn’t work', 'Download Tiptop again.', 'Close', '');
end;

function SetWindowLong(Handle: HWND; Which, Value: Longint): Longint;
external 'SetWindowLongW@user32.dll stdcall';
function SetLayeredWindowAttributes(Handle: HWND; Key: Cardinal; Opacity: Byte; How: Cardinal): Boolean;
external 'SetLayeredWindowAttributes@user32.dll stdcall';

// How far it is, of 1000. Somebody who cancels is heard here too, and then Inno Setup takes back what it did.
procedure CurInstallProgressChanged(Part, All: Integer);
begin
  if (Window = 0) or (All <= 0) then Exit;
  PostMessage(Window, RegisterWindowMessage('Tiptop-Setup'), 1, Round(Part * 1000.0 / All));
  if not IsStopping and CheckForMutexes('Tiptop-Setup-stop-' + IntToStr(Window)) then begin
    IsStopping := True;
    Log('Our window calls it off');
    // Inno Setup takes a cancel only while its own window is shown (`TMainForm.Close`). So for this moment it is, fully transparent.
    SetWindowLong(WizardForm.Handle, -20, $80080);
    SetLayeredWindowAttributes(WizardForm.Handle, 0, 0, 2);
    WizardForm.Visible := True;
    WizardForm.CancelButton.Visible := True;
    WizardForm.CancelButton.Enabled := True;
    WizardForm.Close;
    WizardForm.Visible := False;
  end;
end;

procedure CancelButtonClick(Page: Integer; var Cancel, Confirm: Boolean);
begin
  Confirm := False;
  Log('It is called off');
end;

// Windows can't move or delete a program that runs, and Tiptop stays near the clock. Only the one in this folder: the Store's has the same name.
function Close(Path: String): Boolean;
var
  Windows, Service, All, One: Variant;
  I, Count: Integer;
  From: String;
begin
  Result := False;
  try
    Windows := CreateOleObject('WbemScripting.SWbemLocator');
    Service := Windows.ConnectServer('.', 'root\cimv2');
    All := Service.ExecQuery('SELECT * FROM Win32_Process WHERE Name = ''{#Exe}''');
    Count := All.Count;
    for I := 0 to Count - 1 do begin
      One := All.ItemIndex(I);
      if not VarIsNull(One.ExecutablePath) then begin
        From := One.ExecutablePath;
        if CompareText(From, Path) = 0 then begin
          One.Terminate();
          Result := True;
        end;
      end;
    end;
  except
    Log('Could not look for the open app: ' + GetExceptionMessage);
  end;
end;

// The old version is put aside as a whole. So nothing of it stays in the new one, and it comes back as it was when the new one doesn't get in.
procedure PutAside;
var
  I: Integer;
begin
  if not FileExists(Folder + '\{#Exe}') then begin
    // The power failed in the middle of an update: what is here is only a part.
    if DirExists(Folder) then DelTree(Folder, True, True, True);
    Exit;
  end;
  DelTree(Before, True, True, True);
  WasOpen := Close(Folder + '\{#Exe}');
  for I := 1 to 40 do begin
    if RenameFile(Folder, Before) then Exit;
    Sleep(250);
  end;
  Log('Something still holds the old version');
  Abort;
end;

procedure CurStepChanged(Step: TSetupStep);
begin
  if Step = ssInstall then PutAside;
  if Step = ssPostInstall then begin
    IsIn := True;
    DelTree(Before, True, True, True);
    RegWriteDWordValue(HKCU, Entry, 'Build', {#Build});
    // Our own question instead of Inno Setup's, and nothing to press afterwards.
    RegWriteStringValue(HKCU, Entry, 'UninstallString', '"' + Folder + '\unins000.exe" /VERYSILENT /ASK');
    RegWriteStringValue(HKCU, Entry, 'QuietUninstallString', '"' + Folder + '\unins000.exe" /VERYSILENT');
  end;
end;

procedure DeinitializeSetup;
var
  Code: Integer;
  Options: String;
begin
  // The one behind our window did nothing itself, and another one may be at work.
  if IsIn or (Folder = '') or not WizardSilent then Exit;
  if DirExists(Before) then begin
    DelTree(Folder, True, True, True);
    RenameFile(Before, Folder);
  end;
  // The app ended for this, and until it runs again this PC can't be opened.
  if (WasOpen or Wants('quietly') or (ExpandConstant('{param:AFTER|}') = 'opens')) and not Wants('closed') and FileExists(Folder + '\{#Exe}') then begin
    if not Wants('opens') then Options := '--in-background';
    Exec(Folder + '\{#Exe}', Options, '', SW_SHOWNORMAL, ewNoWait, Code);
  end;
end;

function HasArgument(What: String): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to ParamCount do
    if CompareText(ParamStr(I), What) = 0 then Result := True;
end;

// Nothing holds the app's program any more, so it can go.
function IsFree(Path: String): Boolean;
var
  I: Integer;
begin
  Result := not FileExists(Path);
  for I := 1 to 20 do begin
    if Result then Exit;
    if RenameFile(Path, Path + '.old') then Result := RenameFile(Path + '.old', Path) else Sleep(250);
  end;
end;

// Our window asks. It stays open and waits while this goes on behind it.
function IsAgreed: Boolean;
var
  Ours: String;
  I, Code: Integer;
begin
  Result := False;
  Ours := ExpandConstant('{tmp}\{#Window}');
  Signals := 'Tiptop-' + ExtractFileName(ExpandConstant('{tmp}'));
  if CanShow and CopyFile(ExpandConstant('{app}\{#Window}'), Ours, False) and Exec(Ours, '--remove ' + Signals, '', SW_SHOWNORMAL, ewNoWait, Code) then
    for I := 1 to 100 do
      if CheckForMutexes(Signals) then break else Sleep(200);
  Times := 1;
  while CheckForMutexes(Signals) do begin
    if CheckForMutexes(Signals + '.go' + IntToStr(Times)) then begin
      Close(ExpandConstant('{app}\{#Exe}'));
      Result := IsFree(ExpandConstant('{app}\{#Exe}'));
      if Result then Exit;
      CreateMutex(Signals + '.failed' + IntToStr(Times));
      Times := Times + 1;
    end;
    Sleep(50);
  end;
end;

function InitializeUninstall: Boolean;
var
  Code: Integer;
begin
  // Somebody opened it in its folder. It starts once more in our way as soon as this one is gone.
  if not UninstallSilent then begin
    Exec(ExpandConstant('{app}\{#Window}'), '--again "' + ExpandConstant('{uninstallexe}') + '"', '', SW_SHOWNORMAL, ewNoWait, Code);
    Result := False;
  end
  else
    Result := not HasArgument('/ASK') or IsAgreed;
end;

// Our window lies in this one's own folder for the moment, so that goes only after it.
procedure DeinitializeUninstall;
begin
  if Signals = '' then Exit;
  if Times = 0 then Exit;
  if FileExists(ExpandConstant('{app}\{#Exe}')) then CreateMutex(Signals + '.failed' + IntToStr(Times)) else CreateMutex(Signals + '.done');
  while CheckForMutexes(Signals) do Sleep(100);
end;

// The lists and the keys stay.
procedure CurUninstallStepChanged(Step: TUninstallStep);
begin
  if Step = usUninstall then
    if Close(ExpandConstant('{app}\{#Exe}')) then Sleep(1000);
  if Step = usPostUninstall then begin
    DelTree(ExpandConstant('{app}.before'), True, True, True);
    DelTree(ExpandConstant('{localappdata}\{#Name}\updates'), True, True, True);
  end;
end;
