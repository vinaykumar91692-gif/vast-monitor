; Vast Monitor installer (Inno Setup 6)
#ifndef Version
  #define Version "0.2.0"
#endif
#ifndef AppDir
  #define AppDir "..\..\dist\Vast-Monitor-Windows-x64"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\dist"
#endif

[Setup]
AppId={{8E6D3B1C-4F2B-4C43-9F31-8F0C2B7D6A11}
AppName=Vast Monitor
AppVersion={#Version}
AppVerName=Vast Monitor {#Version}
AppPublisher=Vast Monitor contributors
AppPublisherURL=https://github.com/vinaykumar91692-gif/vast-monitor
AppSupportURL=https://github.com/vinaykumar91692-gif/vast-monitor/issues
AppUpdatesURL=https://github.com/vinaykumar91692-gif/vast-monitor/releases
DefaultDirName={autopf}\Vast Monitor
DefaultGroupName=Vast Monitor
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename=Vast-Monitor-Setup-Windows-x64
SetupIconFile={#AppDir}\VastMonitor.ico
UninstallDisplayIcon={app}\Vast Monitor.exe
UninstallDisplayName=Vast Monitor
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
MinVersion=10.0

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Additional shortcuts:"; Flags: checkedonce

[Files]
Source: "{#AppDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Vast Monitor"; Filename: "{app}\Vast Monitor.exe"
Name: "{group}\Uninstall Vast Monitor"; Filename: "{uninstallexe}"
Name: "{autodesktop}\Vast Monitor"; Filename: "{app}\Vast Monitor.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\Vast Monitor.exe"; Description: "Launch Vast Monitor"; Flags: nowait postinstall skipifsilent
