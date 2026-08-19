[Setup]
AppId={{B8E7C6A1-4F2D-4A3E-9C1B-2D8F5A6E7C90}
AppName=RestoPOS
AppVersion=2.22.1
AppPublisher=RestoPOS
DefaultDirName={autopf}\RestoPOS
DefaultGroupName=RestoPOS
OutputDir=..\installer
OutputBaseFilename=RestoPOS-x86_64-2.22.1+29-Installer
Compression=lzma2
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
DisableProgramGroupPage=yes
PrivilegesRequired=lowest

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Files]
Source: "..\build\windows\x64\runner\Release\cashier_pos.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\build\windows\x64\runner\Release\flutter_windows.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\build\windows\x64\runner\Release\pdfium.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\build\windows\x64\runner\Release\printing_plugin.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\build\windows\x64\runner\Release\screen_retriever_windows_plugin.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\build\windows\x64\runner\Release\window_manager_plugin.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\build\windows\x64\runner\Release\data\*"; DestDir: "{app}\data"; Flags: ignoreversion recursesubdirs

[Icons]
Name: "{group}\RestoPOS"; Filename: "{app}\cashier_pos.exe"
Name: "{group}\Uninstall RestoPOS"; Filename: "{uninstallexe}"
Name: "{autodesktop}\RestoPOS"; Filename: "{app}\cashier_pos.exe"

[Run]
Filename: "{app}\cashier_pos.exe"; Description: "Launch RestoPOS"; Flags: nowait postinstall skipifsilent
