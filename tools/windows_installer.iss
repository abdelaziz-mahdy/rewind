; Inno Setup script for the Rewind Windows installer.
; Built in CI by: ISCC.exe tools\windows_installer.iss  (see release.yml).
;
; Packages the release build at build\windows\x64\runner\Release into a
; standard installer that drops Rewind into Program Files with Start-menu +
; optional desktop shortcuts. Version can be overridden at build time:
;   ISCC.exe /DAppVersion=0.2.0 tools\windows_installer.iss
;
; release.yml runs tools/fetch_libobs_windows.ps1 + tools/bundle_obs_windows.ps1
; against build\windows\x64\runner\Release BEFORE this script, so SrcDir
; already contains the bundled libobs runtime (obs.dll, obs-plugins\64bit\,
; data\, obs-ffmpeg-mux.exe — see bundle_obs_windows.ps1's own layout doc
; comment) alongside rewind.exe/rewind_obs.dll; the single recursive
; [Files] line below picks all of it up. If the SDK wasn't fetched (e.g. a
; local `flutter build windows --release` without running the fetch/bundle
; scripts first), the shim instead built in stub mode and this still
; packages a working app, just without real capture. See ROADMAP.md.

#ifndef AppVersion
  #define AppVersion "0.2.4"
#endif

#define AppName "Rewind"
#define AppExe "rewind.exe"
#define SrcDir "..\build\windows\x64\runner\Release"

[Setup]
AppId={{7B0B5C0D-BEEF-4A11-AA51-C0DE00000001}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=Rewind
; Real, verifiable metadata. An installer with no publisher URL and no
; version resource looks anonymous, which is one of the inputs AV
; heuristics score on (the durable fix is Authenticode signing — see the
; AV-false-positive note in CLAUDE.md's Windows packaging gotchas).
AppPublisherURL=https://github.com/abdelaziz-mahdy/rewind
AppSupportURL=https://github.com/abdelaziz-mahdy/rewind/issues
AppUpdatesURL=https://github.com/abdelaziz-mahdy/rewind/releases
VersionInfoVersion={#AppVersion}
VersionInfoProductName={#AppName}
VersionInfoDescription={#AppName} installer
UninstallDisplayIcon={app}\{#AppExe}
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
OutputDir={#SourcePath}\..\dist
OutputBaseFilename=Rewind-windows-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#SrcDir}\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent
