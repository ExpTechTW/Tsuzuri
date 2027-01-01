; Inno Setup 6 script for Tsuzuri (the TSF text service DLLs and the model).
;   iscc platform\windows\installer\tsuzuri.iss [/DDist=<dir>] [/DAppVersion=0.1.0]
; <Dist> (default: platform\windows\build\dist) holds what CI assembles:
;   x64\Tsuzuri.dll, x86\Tsuzuri.dll, arm64\Tsuzuri.dll (optional), model.tsz (optional: not in git)
; Installs to Program Files\Tsuzuri (readable by UWP / AppContainer apps, which TSF loads the DLL into too)
; and registers each DLL with the matching regsvr32.

#ifndef AppVersion
  #define AppVersion "0.1.0"
#endif
#ifndef Dist
  #define Dist AddBackslash(SourcePath) + "..\build\dist"
#endif
#define HaveArm64 FileExists(Dist + "\arm64\Tsuzuri.dll")
#define HaveModel FileExists(Dist + "\model.tsz")

[Setup]
AppId={{8C0E961A-D9FA-4642-B145-7C86BB9DB928}
AppName=Tsuzuri 綴
AppVersion={#AppVersion}
AppPublisher=Tsuzuri
VersionInfoVersion={#AppVersion}
DefaultDirName={autopf}\Tsuzuri
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; every GUI process loads the text service: never try to close them, replace in-use files at restart instead
CloseApplications=no
RestartApplications=no
SetupIconFile=..\res\tsuzuri.ico
UninstallDisplayIcon={app}\tsuzuri.ico
UninstallDisplayName=Tsuzuri 綴
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
OutputDir={#Dist}\..
OutputBaseFilename=TsuzuriSetup-{#AppVersion}
ShowLanguageDialog=no
LanguageDetectionMethod=uilanguage

[Languages]
#if FileExists(AddBackslash(CompilerPath) + "Languages\ChineseTraditional.isl")
Name: "zh_TW"; MessagesFile: "compiler:Languages\ChineseTraditional.isl"
#endif
Name: "en"; MessagesFile: "compiler:Default.isl"

[Files]
Source: "{#Dist}\x64\Tsuzuri.dll"; DestDir: "{app}\x64"; Check: not IsArm64; \
  Flags: ignoreversion restartreplace uninsrestartdelete regserver 64bit
#if HaveArm64
Source: "{#Dist}\arm64\Tsuzuri.dll"; DestDir: "{app}\arm64"; Check: IsArm64; \
  Flags: ignoreversion restartreplace uninsrestartdelete regserver 64bit
#endif
Source: "{#Dist}\x86\Tsuzuri.dll"; DestDir: "{app}\x86"; \
  Flags: ignoreversion restartreplace uninsrestartdelete regserver 32bit
#if HaveModel
Source: "{#Dist}\model.tsz"; DestDir: "{app}"; Flags: ignoreversion restartreplace uninsrestartdelete
#endif
Source: "..\res\tsuzuri.ico"; DestDir: "{app}"; Flags: ignoreversion
Source: "register.bat"; DestDir: "{app}"; Flags: ignoreversion
Source: "unregister.bat"; DestDir: "{app}"; Flags: ignoreversion

[Messages]
en.FinishedLabel=Tsuzuri is installed. Add it in Settings > Time & language > Language & region > Chinese (Traditional, Taiwan) > Language options > Keyboards. Applications opened before the installation pick it up after they are restarted.
#if FileExists(AddBackslash(CompilerPath) + "Languages\ChineseTraditional.isl")
zh_TW.FinishedLabel=綴已安裝。請到「設定 › 時間與語言 › 語言與地區 › 中文(台灣) › 語言選項 › 鍵盤」加入「Tsuzuri 綴」。安裝前已開啟的 app 要重新開啟才會載入。
#endif
