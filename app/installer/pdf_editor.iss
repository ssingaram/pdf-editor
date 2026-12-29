; PDF Editor installer: per-user (no admin), registers PDF Editor for .pdf files.
#define AppVersion GetEnv("APP_VERSION")
#if AppVersion == ""
  #define AppVersion "0.1.0"
#endif

[Setup]
AppId={{9C8E2B2A-5B7A-4F7E-9E63-2E1C4A6D2F11}
AppName=PDF Editor
AppVersion={#AppVersion}
AppPublisher=Suresh
DefaultDirName={localappdata}\Programs\PDF Editor
DisableProgramGroupPage=yes
DisableDirPage=yes
PrivilegesRequired=lowest
OutputDir=..\..\dist
OutputBaseFilename=PDF-Editor-Setup-{#AppVersion}
Compression=lzma2
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
ChangesAssociations=yes
UninstallDisplayIcon={app}\pdf_editor.exe
UninstallDisplayName=PDF Editor
SetupIconFile=..\windows\runner\resources\app_icon.ico
WizardStyle=modern

[Tasks]
Name: desktopicon; Description: "Create a desktop shortcut"; Flags: unchecked

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{autoprograms}\PDF Editor"; Filename: "{app}\pdf_editor.exe"
Name: "{autodesktop}\PDF Editor"; Filename: "{app}\pdf_editor.exe"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Classes\PDFEditor.Document"; ValueType: string; ValueData: "PDF Document"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\PDFEditor.Document"; ValueType: string; ValueName: "FriendlyTypeName"; ValueData: "PDF Document"
Root: HKCU; Subkey: "Software\Classes\PDFEditor.Document\DefaultIcon"; ValueType: string; ValueData: """{app}\pdf_editor.exe"",0"
Root: HKCU; Subkey: "Software\Classes\PDFEditor.Document\shell\open"; ValueType: string; ValueName: "FriendlyAppName"; ValueData: "PDF Editor"
Root: HKCU; Subkey: "Software\Classes\PDFEditor.Document\shell\open\command"; ValueType: string; ValueData: """{app}\pdf_editor.exe"" ""%1"""
Root: HKCU; Subkey: "Software\Classes\.pdf\OpenWithProgids"; ValueType: string; ValueName: "PDFEditor.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe"; ValueType: string; ValueName: "FriendlyAppName"; ValueData: "PDF Editor"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe\SupportedTypes"; ValueType: string; ValueName: ".pdf"; ValueData: ""
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities"; ValueType: string; ValueName: "ApplicationName"; ValueData: "PDF Editor"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "Edit, annotate, sign and fill PDF files"
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities"; ValueType: string; ValueName: "ApplicationIcon"; ValueData: """{app}\pdf_editor.exe"",0"
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities\FileAssociations"; ValueType: string; ValueName: ".pdf"; ValueData: "PDFEditor.Document"
Root: HKCU; Subkey: "Software\Classes\PDFEditor.Book"; ValueType: string; ValueData: "E-book"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\PDFEditor.Book\DefaultIcon"; ValueType: string; ValueData: """{app}\pdf_editor.exe"",0"
Root: HKCU; Subkey: "Software\Classes\PDFEditor.Book\shell\open"; ValueType: string; ValueName: "FriendlyAppName"; ValueData: "PDF Editor"
Root: HKCU; Subkey: "Software\Classes\PDFEditor.Book\shell\open\command"; ValueType: string; ValueData: """{app}\pdf_editor.exe"" ""%1"""
Root: HKCU; Subkey: "Software\Classes\.epub\OpenWithProgids"; ValueType: string; ValueName: "PDFEditor.Book"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe\SupportedTypes"; ValueType: string; ValueName: ".epub"; ValueData: ""
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities\FileAssociations"; ValueType: string; ValueName: ".epub"; ValueData: "PDFEditor.Book"
Root: HKCU; Subkey: "Software\Classes\.mobi\OpenWithProgids"; ValueType: string; ValueName: "PDFEditor.Book"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe\SupportedTypes"; ValueType: string; ValueName: ".mobi"; ValueData: ""
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities\FileAssociations"; ValueType: string; ValueName: ".mobi"; ValueData: "PDFEditor.Book"
Root: HKCU; Subkey: "Software\Classes\.azw\OpenWithProgids"; ValueType: string; ValueName: "PDFEditor.Book"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe\SupportedTypes"; ValueType: string; ValueName: ".azw"; ValueData: ""
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities\FileAssociations"; ValueType: string; ValueName: ".azw"; ValueData: "PDFEditor.Book"
Root: HKCU; Subkey: "Software\Classes\.azw3\OpenWithProgids"; ValueType: string; ValueName: "PDFEditor.Book"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe\SupportedTypes"; ValueType: string; ValueName: ".azw3"; ValueData: ""
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities\FileAssociations"; ValueType: string; ValueName: ".azw3"; ValueData: "PDFEditor.Book"
Root: HKCU; Subkey: "Software\Classes\.prc\OpenWithProgids"; ValueType: string; ValueName: "PDFEditor.Book"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe\SupportedTypes"; ValueType: string; ValueName: ".prc"; ValueData: ""
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities\FileAssociations"; ValueType: string; ValueName: ".prc"; ValueData: "PDFEditor.Book"
Root: HKCU; Subkey: "Software\Classes\.fb2\OpenWithProgids"; ValueType: string; ValueName: "PDFEditor.Book"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe\SupportedTypes"; ValueType: string; ValueName: ".fb2"; ValueData: ""
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities\FileAssociations"; ValueType: string; ValueName: ".fb2"; ValueData: "PDFEditor.Book"
Root: HKCU; Subkey: "Software\Classes\.cbz\OpenWithProgids"; ValueType: string; ValueName: "PDFEditor.Book"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe\SupportedTypes"; ValueType: string; ValueName: ".cbz"; ValueData: ""
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities\FileAssociations"; ValueType: string; ValueName: ".cbz"; ValueData: "PDFEditor.Book"
Root: HKCU; Subkey: "Software\Classes\.cbr\OpenWithProgids"; ValueType: string; ValueName: "PDFEditor.Book"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe\SupportedTypes"; ValueType: string; ValueName: ".cbr"; ValueData: ""
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities\FileAssociations"; ValueType: string; ValueName: ".cbr"; ValueData: "PDFEditor.Book"
Root: HKCU; Subkey: "Software\Classes\.cb7\OpenWithProgids"; ValueType: string; ValueName: "PDFEditor.Book"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe\SupportedTypes"; ValueType: string; ValueName: ".cb7"; ValueData: ""
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities\FileAssociations"; ValueType: string; ValueName: ".cb7"; ValueData: "PDFEditor.Book"
Root: HKCU; Subkey: "Software\Classes\.cbt\OpenWithProgids"; ValueType: string; ValueName: "PDFEditor.Book"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe\SupportedTypes"; ValueType: string; ValueName: ".cbt"; ValueData: ""
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities\FileAssociations"; ValueType: string; ValueName: ".cbt"; ValueData: "PDFEditor.Book"
Root: HKCU; Subkey: "Software\Classes\.kfx\OpenWithProgids"; ValueType: string; ValueName: "PDFEditor.Book"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe\SupportedTypes"; ValueType: string; ValueName: ".kfx"; ValueData: ""
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities\FileAssociations"; ValueType: string; ValueName: ".kfx"; ValueData: "PDFEditor.Book"
Root: HKCU; Subkey: "Software\Classes\.djv\OpenWithProgids"; ValueType: string; ValueName: "PDFEditor.Book"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe\SupportedTypes"; ValueType: string; ValueName: ".djv"; ValueData: ""
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities\FileAssociations"; ValueType: string; ValueName: ".djv"; ValueData: "PDFEditor.Book"
Root: HKCU; Subkey: "Software\Classes\.djvu\OpenWithProgids"; ValueType: string; ValueName: "PDFEditor.Book"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\pdf_editor.exe\SupportedTypes"; ValueType: string; ValueName: ".djvu"; ValueData: ""
Root: HKCU; Subkey: "Software\PDFEditor\Capabilities\FileAssociations"; ValueType: string; ValueName: ".djvu"; ValueData: "PDFEditor.Book"
Root: HKCU; Subkey: "Software\RegisteredApplications"; ValueType: string; ValueName: "PDF Editor"; ValueData: "Software\PDFEditor\Capabilities"; Flags: uninsdeletevalue

[Run]
Filename: "ms-settings:defaultapps?registeredAppUser=PDF%20Editor"; Description: "Make PDF Editor the default app for PDF files (opens Settings)"; Flags: postinstall shellexec skipifsilent nowait
Filename: "{app}\pdf_editor.exe"; Description: "Open PDF Editor"; Flags: postinstall nowait skipifsilent unchecked
