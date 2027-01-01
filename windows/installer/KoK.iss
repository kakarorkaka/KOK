#ifndef PublishDir
  #error PublishDir is required
#endif
#ifndef PackageDir
  #error PackageDir is required
#endif
#define ProductVersion GetFileVersion(PublishDir + "\KoK.exe")

[Setup]
AppId={{FE20DA95-72B4-4C2A-BF4D-383AB77B149A}
AppName=KoK Preview
AppVersion={#ProductVersion}
AppPublisher=KoK
AppMutex=Local\KoK.Windows.SingleInstance
PrivilegesRequired=lowest
DefaultDirName={localappdata}\Programs\KoK Preview
DisableDirPage=yes
DisableProgramGroupPage=yes
MinVersion=10.0.19041
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#PackageDir}
OutputBaseFilename=KoK-7.0-Preview-Setup-x64
SetupIconFile=..\src\KoK.Windows\Resources\kok.ico
UninstallDisplayIcon={app}\KoK.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=no
RestartApplications=no
VersionInfoVersion={#ProductVersion}

[Files]
Source: "{#PublishDir}\*"; DestDir: "{app}"; Excludes: "install.cmd,install.ps1,*.pdb"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\KoK Preview"; Filename: "{app}\KoK.exe"; WorkingDir: "{app}"

[Run]
Filename: "{app}\KoK.exe"; Description: "Open KoK Preview"; Flags: nowait postinstall skipifsilent
