Unicode true
RequestExecutionLevel user
ManifestDPIAware true
Name "FrameMatter 0.1"
OutFile "${OUTFILE}"
InstallDir "$LOCALAPPDATA\Programs\FrameMatter\0.1"
Icon "${ICON}"
SetCompressor zlib
VIProductVersion "0.1.0.0"
VIAddVersionKey "ProductName" "FrameMatter"
VIAddVersionKey "FileDescription" "FrameMatter Windows x64 Setup"
VIAddVersionKey "FileVersion" "0.1"
VIAddVersionKey "LegalCopyright" "FrameMatter and SpektraLab contributors"
!include MUI2.nsh
!include x64.nsh
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_OK "FrameMatter requires Windows x64." /SD IDOK
    Abort
  ${EndIf}
FunctionEnd

Section "FrameMatter"
  IfFileExists "$INSTDIR\*.*" 0 empty
    MessageBox MB_OK "请选择尚未使用的安装目录。 Choose a new directory." /SD IDOK
    SetErrorLevel 2
    Abort
  empty:
  SetOutPath "$INSTDIR"
  File /r "${APPDIR}/*"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  IfSilent finish
  CreateShortcut "$SMPROGRAMS\FrameMatter 0.1.lnk" "$INSTDIR\FrameMatter.exe"
  FileOpen $0 "$INSTDIR\start-menu.txt" w
  FileWrite $0 "FrameMatter 0.1"
  FileClose $0
  finish:
SectionEnd

Section "Uninstall"
  IfFileExists "$INSTDIR\start-menu.txt" 0 files
    Delete "$SMPROGRAMS\FrameMatter 0.1.lnk"
    Delete "$INSTDIR\start-menu.txt"
  files:
  !include "${MANIFEST}"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
