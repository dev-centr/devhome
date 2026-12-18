; DevCentr Vibrato per-user setup. Compile from CI / scripts/package-windows.ps1:
;   makensis /DPAYLOAD_DIR=... /DOUT_FILE=... /DPRODUCT_VERSION=... Vibrato.nsi
!include "MUI2.nsh"

!ifndef PRODUCT_NAME
  !define PRODUCT_NAME "DevCentr Vibrato"
!endif
!ifndef PRODUCT_SHORT_NAME
  !define PRODUCT_SHORT_NAME "Vibrato"
!endif
!ifndef PRODUCT_VERSION
  !define PRODUCT_VERSION "0.0.0"
!endif
!ifndef PRODUCT_PUBLISHER
  !define PRODUCT_PUBLISHER "DevCentr"
!endif
!ifndef PAYLOAD_DIR
  !error "PAYLOAD_DIR must be defined (folder containing Vibrato.exe)"
!endif
!ifndef OUT_FILE
  !define OUT_FILE "Vibrato-windows-x64-setup.exe"
!endif

Name "${PRODUCT_NAME} ${PRODUCT_VERSION}"
OutFile "${OUT_FILE}"
InstallDir "$LOCALAPPDATA\Programs\${PRODUCT_SHORT_NAME}"
InstallDirRegKey HKCU "Software\${PRODUCT_PUBLISHER}\${PRODUCT_NAME}" "InstallDir"
RequestExecutionLevel user
Unicode true
SetCompressor lzma
ShowInstDetails show

!define MUI_ABORTWARNING
!ifndef MUI_ICON
  !define MUI_ICON "${PAYLOAD_DIR}\vibrato.ico"
!endif
!ifndef MUI_UNICON
  !define MUI_UNICON "${PAYLOAD_DIR}\vibrato.ico"
!endif
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Section "Install"
  ; Stop running Vibrato / helpersd processes so files are not locked during upgrade.
  nsExec::Exec /TIMEOUT=5000 '"$SYSDIR\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -WindowStyle Hidden -Command "Get-Process -Name Vibrato,helpersd -ErrorAction SilentlyContinue | Stop-Process -Force"'
  SetOutPath "$INSTDIR"
  File "${PAYLOAD_DIR}\Vibrato.exe"
  File /nonfatal "${PAYLOAD_DIR}\helpersd.exe"
  File /nonfatal "${PAYLOAD_DIR}\vibrato.ico"
  File /nonfatal "${PAYLOAD_DIR}\LICENSE"
  File /nonfatal "${PAYLOAD_DIR}\fallback-tools.json"
  File /nonfatal "${PAYLOAD_DIR}\fallback-advisor.kdl"
  File /nonfatal "${PAYLOAD_DIR}\fallback-advisor.json"
  File /nonfatal "${PAYLOAD_DIR}\distro-guide.kdl"
  File /nonfatal "${PAYLOAD_DIR}\content-types.kdl"
  File /nonfatal "${PAYLOAD_DIR}\ai_stack_domain_pack.kdl"
  File /nonfatal "${PAYLOAD_DIR}\agent_shell_registry.kdl"
  SetOutPath "$INSTDIR\languages"
  File /nonfatal "${PAYLOAD_DIR}\languages\*.kdl"
  SetOutPath "$INSTDIR\fonts"
  File /nonfatal "${PAYLOAD_DIR}\fonts\*.ttf"
  File /nonfatal "${PAYLOAD_DIR}\fonts\OFL.txt"
  SetOutPath "$INSTDIR"
  ; Pre-dui builds shipped a FreeType DLL and a dlangui layout file; drop them on upgrade.
  Delete "$INSTDIR\libfreetype-6.dll"
  RMDir /r "$INSTDIR\ui"

  CreateDirectory "$SMPROGRAMS\${PRODUCT_NAME}"
  CreateShortCut "$SMPROGRAMS\${PRODUCT_NAME}\${PRODUCT_NAME}.lnk" "$INSTDIR\Vibrato.exe"

  WriteUninstaller "$INSTDIR\Uninstall.exe"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
    "DisplayName" "${PRODUCT_NAME}"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
    "DisplayVersion" "${PRODUCT_VERSION}"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
    "Publisher" "${PRODUCT_PUBLISHER}"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
    "URLInfoAbout" "https://devcentr.org/vibrato"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
    "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
    "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
    "DisplayIcon" "$INSTDIR\Vibrato.exe"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
    "InstallLocation" "$INSTDIR"
  WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
    "NoModify" 1
  WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
    "NoRepair" 1
  WriteRegStr HKCU "Software\${PRODUCT_PUBLISHER}\${PRODUCT_NAME}" "InstallDir" "$INSTDIR"
SectionEnd

Section "Uninstall"
  nsExec::Exec /TIMEOUT=5000 '"$SYSDIR\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -WindowStyle Hidden -Command "Get-Process -Name Vibrato,helpersd -ErrorAction SilentlyContinue | Stop-Process -Force"'
  Delete "$SMPROGRAMS\${PRODUCT_NAME}\${PRODUCT_NAME}.lnk"
  RMDir "$SMPROGRAMS\${PRODUCT_NAME}"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir /r "$INSTDIR"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}"
  DeleteRegKey HKCU "Software\${PRODUCT_PUBLISHER}\${PRODUCT_NAME}"
SectionEnd
