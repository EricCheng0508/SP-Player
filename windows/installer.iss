; SP Player installer script (Inno Setup 6)
; Bundles the Flutter Windows Release output into a single setup.exe.
; All paths are relative to this script (repo portable — no machine-specific
; absolute paths): {#SourcePath} is the directory containing this script.

#define AppVersion "0.10.14"

[Setup]
AppName=SP Player
AppVersion={#AppVersion}
AppPublisher=EricCheng0508
AppPublisherURL=https://github.com/EricCheng0508/SP-Player
DefaultDirName={autopf}\SP Player
DefaultGroupName=SP Player
UninstallDisplayName=SP Player
OutputDir={#SourcePath}\..\build\installer
OutputBaseFilename=SPPlayer-Setup-{#AppVersion}
Compression=lzma2/normal
SolidCompression=yes
LZMANumBlockThreads=8
ArchitecturesInstallIn64BitMode=x64compatible
ArchitecturesAllowed=x64compatible
PrivilegesRequired=admin
SetupIconFile={#SourcePath}\runner\resources\app_icon.ico
WizardStyle=modern
DisableProgramGroupPage=yes

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Additional:"

[Files]
; App binaries only. Runtimes/models under components are installed separately.
; Application updates must not bundle or remove those installed components.
Source: "{#SourcePath}\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Excludes: "components"; Flags: recursesubdirs createallsubdirs ignoreversion

[Icons]
Name: "{group}\SP Player"; Filename: "{app}\sp_player.exe"
Name: "{group}\Uninstall SP Player"; Filename: "{uninstallexe}"
Name: "{autodesktop}\SP Player"; Filename: "{app}\sp_player.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\sp_player.exe"; Description: "Launch SP Player"; Flags: nowait postinstall skipifsilent
