Unicode true
RequestExecutionLevel user
ManifestDPIAware true
Name "FrameMatter Windows Build 2"
OutFile "${OUTFILE}"
InstallDir "$LOCALAPPDATA\Programs\FrameMatter\0.2.0"
Icon "${ICON}"
SetCompressor zlib
VIProductVersion "0.2.0.0"
VIAddVersionKey "ProductName" "FrameMatter"
VIAddVersionKey "ProductVersion" "0.2.0"
VIAddVersionKey "FileDescription" "FrameMatter Windows Build 2 x64 Setup"
VIAddVersionKey "FileVersion" "0.2.0"
VIAddVersionKey "LegalCopyright" "FrameMatter and SpektraLab contributors"
!include MUI2.nsh
!include x64.nsh
!include FileFunc.nsh
Var Backup
Var Stage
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
  StrCpy $Backup ""
  StrCpy $Stage "$INSTDIR.fm-staging"
  IfFileExists "$Stage\*.*" refuse
  IfFileExists "$Stage" refuse
  IfFileExists "$INSTDIR\*.*" 0 empty
  IfFileExists "$INSTDIR\Uninstall.exe" 0 refuse
  IfFileExists "$INSTDIR\FrameMatter.exe" 0 refuse
  IfFileExists "$INSTDIR\spektralab-host.exe" 0 refuse
  IfFileExists "$INSTDIR\host\engine\spektrafilm_constants.bin" 0 refuse
  IfSilent unattended
    MessageBox MB_YESNO|MB_DEFBUTTON2 "升级并将原目录完整保留为 .previous 备份？ Upgrade and keep the entire old folder as a .previous backup?" IDYES upgrade
    Goto refuse
  unattended:
    ${GetParameters} $0
    ClearErrors
    ${GetOptions} $0 "/UPGRADE" $1
    IfErrors refuse
  upgrade:
    StrCpy $Backup "$INSTDIR.previous"
    StrCpy $1 0
  next:
    IfFileExists "$Backup\*.*" taken
    IfFileExists "$Backup" 0 extract
  taken:
    IntOp $1 $1 + 1
    StrCpy $Backup "$INSTDIR.previous-$1"
    Goto next
  empty:
    StrCpy $Stage "$INSTDIR"
  extract:
    ClearErrors
    SetOutPath "$Stage"
    File /r "${APPDIR}/*"
    WriteUninstaller "$Stage\Uninstall.exe"
    IfErrors refuse
    StrCmp $Backup "" shortcuts
    SetOutPath "$TEMP"
    ClearErrors
    Rename "$INSTDIR" "$Backup"
    IfErrors refuse
    IfFileExists "$Backup\start-menu.txt" 0 +2
    CopyFiles /SILENT "$Backup\start-menu.txt" "$Stage"
    ClearErrors
    Rename "$Stage" "$INSTDIR"
    IfErrors 0 moved
    Rename "$Backup" "$INSTDIR"
    Goto refuse
  moved:
    ; Backup remains intact.
    Goto shortcuts
  refuse:
    MessageBox MB_OK "请关闭程序，检查备份与暂存目录，或改用新目录。 Close FrameMatter and check backups or choose an empty directory." /SD IDOK
    SetErrorLevel 2
    Abort
  shortcuts:
  IfSilent finish
  CreateShortcut "$SMPROGRAMS\FrameMatter Windows Build 2.lnk" "$INSTDIR\FrameMatter.exe"
  FileOpen $0 "$INSTDIR\start-menu.txt" w
  FileWrite $0 "$INSTDIR"
  FileClose $0
  finish:
SectionEnd

Section "Uninstall"
  IfFileExists "$INSTDIR\start-menu.txt" 0 files
    FileOpen $0 "$INSTDIR\start-menu.txt" r
    FileRead $0 $1
    FileClose $0
    StrCmp $1 "$INSTDIR" 0 +2
    Delete "$SMPROGRAMS\FrameMatter Windows Build 2.lnk"
    Delete "$INSTDIR\start-menu.txt"
  files:
  !include "${MANIFEST}"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
SectionEnd
