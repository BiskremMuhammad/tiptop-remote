; One .exe that puts Tiptop on a PC, for this person only and without administrator rights. installer.ps1 builds it.
#define Name "Tiptop Remote"
#define Exe "Tiptop Remote.exe"

[Setup]
; Never another one: a new version finds the old one by it.
AppId={{0B9B6E0B-5B0E-4C0B-9A0C-5C6A4F8F1D27}
AppName={#Name}
AppVersion={#Version}
AppVerName={#Name}
AppPublisher=biskremer
AppPublisherURL=https://tiptop.biskremer.com
AppSupportURL=https://tiptop.biskremer.com/support
VersionInfoVersion={#Version}
PrivilegesRequired=lowest
ArchitecturesAllowed=x64os
MinVersion=10.0.22000
; Not "{localappdata}\Tiptop Remote": there are the lists, and removing the app must not touch them.
DefaultDirName={localappdata}\Programs\{#Name}
UsePreviousAppDir=no
DisableDirPage=yes
DisableProgramGroupPage=yes
; Somebody may put a new version in from afar, through Tiptop itself. So it closes the old one, and starts the new one without another press.
DisableFinishedPage=yes
CloseApplications=force
RestartApplications=no
OutputBaseFilename=Tiptop-Setup
SetupIconFile=Tiptop.ico
WizardStyle=modern dynamic
WizardSmallImageFile=Logos\Square150x150Logo.png
UninstallDisplayIcon={app}\{#Exe}
UninstallDisplayName={#Name}
Compression=lzma2/max
SolidCompression=yes

[Messages]
WizardReady=Install Tiptop Remote
ReadyLabel1=Only for you, on this PC.
ReadyLabel2b=Press Install to go on.
OnlyOnTheseArchitectures=Tiptop needs Windows 11 on a PC with an Intel or AMD processor.
WinVersionTooLowError=Tiptop needs Windows 11 on a PC with an Intel or AMD processor.

[InstallDelete]
; What an older version brought and this one doesn't. A library that nobody updates any more must not stay beside the app.
Type: files; Name: "{app}\*.dll"
Type: files; Name: "{app}\*.winmd"
Type: filesandordirs; Name: "{app}\Devices"

[Files]
Source: "{#App}\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{userprograms}\{#Name}"; Filename: "{app}\{#Exe}"

[Registry]
; The app writes these itself when it starts with Windows (`LoginItem`). They go with it.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueName: "{#Name}"; ValueType: none; Flags: dontcreatekey uninsdeletevalue
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"; ValueName: "{#Name}"; ValueType: none; Flags: dontcreatekey uninsdeletevalue

[Run]
Filename: "{app}\{#Exe}"; Flags: nowait

[Code]
// The Store's copy has taken over the lists: see `moving.rs`. Two copies would be the same device twice.
function InitializeSetup: Boolean;
begin
  Result := not FileExists(ExpandConstant('{localappdata}\Packages\biskremer.TiptopRemote_drsmqkmzvjyq0\LocalState\Tiptop\moved.sealed'));
  if not Result then
    SuppressibleMsgBox('Tiptop is already on this PC, from the Microsoft Store. Open it from the Start menu.', mbInformation, MB_OK, IDOK);
end;

// Windows can't delete a program that runs, and Tiptop stays near the clock. Only the one in this folder: the Store's has the same name.
procedure Close;
var
  Service, All, One: Variant;
  I: Integer;
begin
  try
    Service := CreateOleObject('WbemScripting.SWbemLocator').ConnectServer('.', 'root\cimv2');
    All := Service.ExecQuery('SELECT * FROM Win32_Process WHERE Name = ''{#Exe}''');
    for I := 0 to All.Count - 1 do
    begin
      One := All.ItemIndex(I);
      if not VarIsNull(One.ExecutablePath) then
        if CompareText(One.ExecutablePath, ExpandConstant('{app}\{#Exe}')) = 0 then
          One.Terminate();
    end;
    Sleep(1000);
  except
    Log('Could not look for the open app: ' + GetExceptionMessage);
  end;
end;

// The lists and the keys stay, so nothing is lost when the Store's copy or a new one comes.
procedure CurUninstallStepChanged(Step: TUninstallStep);
begin
  if Step = usUninstall then Close;
end;
