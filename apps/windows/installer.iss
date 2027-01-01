; One .exe that puts Tiptop on a PC, for this person only and without administrator rights. installer.ps1 builds it.
; The app starts the same one for its own updates, with /VERYSILENT and /AFTER=opens, quietly or closed: what Tiptop does afterwards (`updates.rs`).
#define Name "Tiptop Remote"
#define Exe "Tiptop Remote.exe"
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
WizardStyle=modern dynamic
WizardSmallImageFile=Logos\Square150x150Logo.scale-100.png
WizardSmallImageFileDynamicDark=Logos\Square150x150Logo.scale-100.png
UninstallDisplayIcon={app}\{#Exe}
UninstallDisplayName={#Name}
Compression=lzma2/max
SolidCompression=yes

[Messages]
SetupAppTitle=Tiptop Remote
SetupWindowTitle=Tiptop Remote
ButtonInstall=Install
WizardReady=Install Tiptop Remote
ReadyLabel1=Your desktops at your fingertips
ReadyLabel2a=
ReadyLabel2b=
WizardInstalling=Installing…
InstallingLabel=
UninstallAppTitle=Tiptop Remote
UninstallAppFullTitle=Tiptop Remote
WizardUninstalling=Removing…

[Files]
Source: "{#App}\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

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
  WasOpen, IsIn: Boolean;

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

function InitializeSetup: Boolean;
var
  Newest: Cardinal;
  Code: Integer;
begin
  Result := False;
  Folder := ExpandConstant('{localappdata}\Programs\{#Name}');
  Before := Folder + '.before';
  if not IsX64OS then
    Says('Tiptop doesn’t run on this PC', 'It needs an Intel or AMD processor.', 'Close', '')
  // 10.0.22000
  else if GetWindowsVersion < $0A0055F0 then
    Says('Tiptop needs Windows 11', 'This PC has an older Windows.', 'Close', '')
  // The Store's copy has taken over the lists: see `moving.rs`. Two copies would be the same device twice.
  else if FileExists(ExpandConstant('{localappdata}\Packages\') + Family + '\LocalState\Tiptop\moved.sealed') then begin
    if Says('Tiptop is already on this PC', 'It’s from the Microsoft Store.', 'Open Tiptop', 'Close') then
      Exec(ExpandConstant('{win}\explorer.exe'), 'shell:AppsFolder\' + Family + '!App', '', SW_SHOWNORMAL, ewNoWait, Code);
  end
  // Whoever still has an old file of ours must not go back to an old version with it.
  else if RegQueryDWordValue(HKCU, Entry, 'Build', Newest) and (Newest > {#Build}) and FileExists(Folder + '\{#Exe}') then
    Says('A newer Tiptop is already on this PC', 'Open it from the Start menu.', 'Close', '')
  else
    Result := True;
end;

procedure CurPageChanged(Page: Integer);
begin
  if not FileExists(Folder + '\{#Exe}') then Exit;
  if Page = wpReady then begin
    WizardForm.PageNameLabel.Caption := 'Update Tiptop Remote';
    WizardForm.ReadyLabel.Caption := 'Tiptop closes for a moment. Open connections end.';
    WizardForm.NextButton.Caption := 'Update';
  end
  else if Page = wpInstalling then
    WizardForm.PageNameLabel.Caption := 'Updating…';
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
  Says('That didn’t work', 'Nothing was installed. Try again.', 'Close', '');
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
    RegWriteStringValue(HKCU, Entry, 'UninstallString', '"' + Folder + '\unins000.exe" /SILENT /ASK');
  end;
end;

procedure DeinitializeSetup;
var
  Code: Integer;
  Options: String;
begin
  if IsIn or (Folder = '') then Exit;
  if DirExists(Before) then begin
    DelTree(Folder, True, True, True);
    RenameFile(Before, Folder);
  end;
  // The app ended for this, and until it runs again this PC can't be opened.
  if (WasOpen or (ExpandConstant('{param:AFTER|}') <> '')) and not Wants('closed') and FileExists(Folder + '\{#Exe}') then begin
    if not Wants('opens') then Options := '--in-background';
    Exec(Folder + '\{#Exe}', Options, '', SW_SHOWNORMAL, ewNoWait, Code);
  end;
end;

function InitializeUninstall: Boolean;
var
  I: Integer;
  Labels: TArrayOfString;
begin
  Result := True;
  SetArrayLength(Labels, 2);
  Labels[0] := 'Remove';
  Labels[1] := 'Cancel';
  for I := 1 to ParamCount do
    if CompareText(ParamStr(I), '/ASK') = 0 then
      Result := TaskDialogMsgBox('Remove Tiptop Remote?', 'Your device list stays on this PC, for when you come back.', mbConfirmation, MB_OKCANCEL, Labels, 0) = IDOK;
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
