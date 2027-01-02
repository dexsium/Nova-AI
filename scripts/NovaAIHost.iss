[Setup]
AppName=Nova AI Host
AppVersion=0.1.0
DefaultDirName={localappdata}\NovaAI\App
DefaultGroupName=Nova AI
PrivilegesRequired=lowest
OutputDir=..\dist
OutputBaseFilename=NovaAIHost-Setup-x64
ArchitecturesAllowed=x64compatible
Compression=lzma
SolidCompression=yes
UninstallDisplayName=Nova AI Host

[Files]
Source: "..\host\*.py"; DestDir: "{app}\host"; Flags: ignoreversion recursesubdirs
Source: "..\agent\*.py"; DestDir: "{app}\agent"; Flags: ignoreversion recursesubdirs
Source: "..\relay\*.py"; DestDir: "{app}\relay"; Flags: ignoreversion recursesubdirs
Source: "..\scripts\create_tls.py"; DestDir: "{app}\scripts"; Flags: ignoreversion
Source: "..\skills\*"; DestDir: "{app}\skills"; Flags: ignoreversion recursesubdirs
Source: "..\scripts\launch.cmd"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\Nova AI Host"; Filename: "{app}\launch.cmd"; WorkingDir: "{app}"
Name: "{group}\Uninstall"; Filename: "{uninstallexe}"

[Run]
Filename: "{app}\launch.cmd"; Description: "Launch Nova AI Host"; Flags: postinstall nowait skipifsilent shellexec
