#define MyAppVersion "0.6.0"
[Setup]
AppId={{B205E53F-86A2-421A-9A88-B48CFB59ECF4}
AppName=FCOnline Alert
AppVersion={#MyAppVersion}
DefaultDirName={localappdata}\Programs\FCOnlineAlert
DefaultGroupName=FCOnline Alert
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=output
OutputBaseFilename=FIFA_Alert_Setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
UninstallDisplayIcon={app}\FCOnlineAlert.exe
SetupLogging=yes
[Languages]
Name: "korean"; MessagesFile: "compiler:Languages\Korean.isl"
[Tasks]
Name: "desktopicon"; Description: "바탕 화면 바로 가기 만들기"; GroupDescription: "추가 작업:"
[Files]
Source: "dist\FCOnlineAlert\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
[Icons]
Name: "{autoprograms}\FC온라인 알림"; Filename: "{app}\FCOnlineAlert.exe"
Name: "{autodesktop}\FC온라인 알림"; Filename: "{app}\FCOnlineAlert.exe"; Tasks: desktopicon
[Run]
Filename: "{app}\FCOnlineAlert.exe"; Description: "FC온라인 알림 실행"; Flags: nowait postinstall skipifsilent
