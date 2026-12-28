; DevHome per-user setup. Compile from CI / scripts/package-windows.ps1:
;   makensis /DPAYLOAD_DIR=... /DOUT_FILE=... /DPRODUCT_VERSION=... Vibrato.nsi
!include "MUI2.nsh"
!include "FileFunc.nsh"
!include "LogicLib.nsh"
!include "nsDialogs.nsh"
!include "WinMessages.nsh"

!ifndef PRODUCT_NAME
  !define PRODUCT_NAME "DevHome"
!endif
!ifndef PRODUCT_SHORT_NAME
  !define PRODUCT_SHORT_NAME "DevCentr"
!endif
!ifndef PRODUCT_VERSION
  !define PRODUCT_VERSION "0.0.0"
!endif
!ifndef PRODUCT_PUBLISHER
  !define PRODUCT_PUBLISHER "DevCentr"
!endif
!ifndef PAYLOAD_DIR
  !error "PAYLOAD_DIR must be defined (folder containing DevHome.exe)"
!endif
!ifndef OUT_FILE
  !define OUT_FILE "DevHome-windows-x64-setup.exe"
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
  !define MUI_ICON "${PAYLOAD_DIR}\devhome.ico"
!endif
!ifndef MUI_UNICON
  !define MUI_UNICON "${PAYLOAD_DIR}\devhome.ico"
!endif
!insertmacro MUI_PAGE_WELCOME
Page custom IbexScopePageCreate IbexScopePageLeave
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Var IbexLogPath
Var IbexVerbose
Var IbexStdOut
Var IbexStdErr
Var IbexIsAllUsers
Var IbexScopeDlg
Var IbexRadioUser
Var IbexRadioAll
Var IbexCmdParams

Function .onInit
  StrCpy $IbexIsAllUsers "0"
  SetShellVarContext current
  ${GetParameters} $IbexCmdParams
  ClearErrors
  ${GetOptions} $IbexCmdParams "/ALLUSERS" $R0
  ${IfNot} ${Errors}
    UserInfo::GetAccountType
    Pop $R1
    ${If} $R1 == "Admin"
      StrCpy $IbexIsAllUsers "1"
      SetShellVarContext all
      SetRegView 64
      ClearErrors
      ${GetOptions} $IbexCmdParams "/D=" $R2
      ${If} ${Errors}
        ReadRegStr $R3 HKLM "Software\${PRODUCT_PUBLISHER}\${PRODUCT_NAME}" "InstallDir"
        ${If} $R3 != ""
          StrCpy $INSTDIR $R3
        ${Else}
          StrCpy $INSTDIR "$PROGRAMFILES64\${PRODUCT_SHORT_NAME}"
        ${EndIf}
      ${EndIf}
    ${Else}
      ExecShell "runas" "$EXEPATH" "$IbexCmdParams"
      Quit
    ${EndIf}
  ${EndIf}
FunctionEnd

Function IbexScopeOnChange
  Pop $0
  ${NSD_GetState} $IbexRadioAll $0
  GetDlgItem $1 $HWNDPARENT 1
  ${If} $0 == ${BST_CHECKED}
    SendMessage $1 0x160C 0 1 ; BCM_SETSHIELD
  ${Else}
    SendMessage $1 0x160C 0 0
  ${EndIf}
FunctionEnd

Function IbexScopePageCreate
  ${If} ${Silent}
    Abort
  ${EndIf}
  ${If} $IbexIsAllUsers == "1"
    Abort
  ${EndIf}
  !insertmacro MUI_HEADER_TEXT "Choose Install Scope" "Select whether to install ${PRODUCT_NAME} for your account only or for all users."
  nsDialogs::Create 1018
  Pop $IbexScopeDlg
  ${If} $IbexScopeDlg == error
    Abort
  ${EndIf}
  ${NSD_CreateLabel} 0 0 100% 18u "Choose who should be able to use ${PRODUCT_NAME}:"
  Pop $0
  ${NSD_CreateRadioButton} 8u 24u 95% 14u "Install just for me (recommended)"
  Pop $IbexRadioUser
  ${NSD_Check} $IbexRadioUser
  ${NSD_OnClick} $IbexRadioUser IbexScopeOnChange
  ${NSD_CreateLabel} 20u 39u 90% 24u "Installs to your user folder with silent automatic updates (no admin prompt)."
  Pop $0
  ${NSD_CreateRadioButton} 8u 70u 95% 14u "Install for all users (Program Files)"
  Pop $IbexRadioAll
  ${NSD_OnClick} $IbexRadioAll IbexScopeOnChange
  ${NSD_CreateLabel} 20u 85u 90% 26u "Installs for all Windows accounts in Program Files (requires administrator approval via UAC)."
  Pop $0
  GetDlgItem $1 $HWNDPARENT 1
  SendMessage $1 0x160C 0 0
  nsDialogs::Show
FunctionEnd

Function IbexScopePageLeave
  ${NSD_GetState} $IbexRadioAll $0
  ${If} $0 == ${BST_CHECKED}
    UserInfo::GetAccountType
    Pop $R1
    ${If} $R1 == "Admin"
      StrCpy $IbexIsAllUsers "1"
      SetShellVarContext all
      SetRegView 64
      StrCpy $INSTDIR "$PROGRAMFILES64\${PRODUCT_SHORT_NAME}"
    ${Else}
      ClearErrors
      ExecShell "runas" "$EXEPATH" "/ALLUSERS $IbexCmdParams"
      ${If} ${Errors}
        Abort
      ${EndIf}
      Quit
    ${EndIf}
  ${EndIf}
FunctionEnd

Function un.onInit
  StrCpy $IbexIsAllUsers "0"
  SetShellVarContext current
  SetRegView 64
  ReadRegStr $R0 HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" "InstallLocation"
  ${If} $R0 != ""
  ${AndIf} $R0 == $INSTDIR
    StrCpy $IbexIsAllUsers "1"
    SetShellVarContext all
    UserInfo::GetAccountType
    Pop $R1
    ${If} $R1 != "Admin"
      ${GetParameters} $R2
      ExecShell "runas" "$EXEPATH" "$R2"
      Quit
    ${EndIf}
  ${EndIf}
FunctionEnd

!macro DEFINE_VIBRATO_LOG PREFIX DEFAULT_DIR DEFAULT_FILE
Function ${PREFIX}IbexLogInit
  Push $R0
  Push $R1
  Push $R2
  StrCpy $IbexVerbose "0"
  StrCpy $IbexLogPath "${DEFAULT_DIR}\${DEFAULT_FILE}"
  ${GetParameters} $R0
  ClearErrors
  ${GetOptions} $R0 "/LOG=" $R1
  ${IfNot} ${Errors}
    ${If} $R1 != ""
      StrCpy $IbexLogPath $R1
    ${EndIf}
  ${EndIf}
  ClearErrors
  ${GetOptions} $R0 "/HEADLESS" $R1
  ${IfNot} ${Errors}
    StrCpy $IbexVerbose "1"
  ${EndIf}
  ClearErrors
  ${GetOptions} $R0 "/VERBOSE" $R1
  ${IfNot} ${Errors}
    StrCpy $IbexVerbose "1"
  ${EndIf}
  ClearErrors
  ${GetParent} $IbexLogPath $R2
  ${If} $R2 != ""
    CreateDirectory $R2
  ${EndIf}
  System::Call 'kernel32::GetStdHandle(i -11) p .r1'
  StrCpy $IbexStdOut $1
  System::Call 'kernel32::GetStdHandle(i -12) p .r1'
  StrCpy $IbexStdErr $1
  ${If} $IbexStdOut == 0
  ${OrIf} $IbexStdOut == -1
    ${If} $IbexStdErr == 0
    ${OrIf} $IbexStdErr == -1
      ${If} ${Silent}
      ${OrIf} $IbexVerbose == "1"
        System::Call 'kernel32::AttachConsole(i -1) i .r2'
        ${If} $2 != 0
          System::Call 'kernel32::GetStdHandle(i -11) p .r1'
          StrCpy $IbexStdOut $1
          System::Call 'kernel32::GetStdHandle(i -12) p .r1'
          StrCpy $IbexStdErr $1
        ${EndIf}
      ${EndIf}
    ${EndIf}
  ${EndIf}
  Pop $R2
  Pop $R1
  Pop $R0
FunctionEnd

Function ${PREFIX}IbexLogWrite
  Exch $R4
  Exch
  Exch $R5
  Push $0
  Push $1
  Push $2
  Push $3
  Push $R6
  StrCpy $0 "[devhome-setup][$R4] $R5"
  ${If} $IbexLogPath != ""
    ClearErrors
    FileOpen $R6 $IbexLogPath a
    ${IfNot} ${Errors}
      FileSeek $R6 0 END
      FileWrite $R6 "$0$\r$\n"
      FileClose $R6
    ${EndIf}
  ${EndIf}
  StrCpy $1 "0"
  ${If} $R4 == "ERR"
  ${OrIf} $R4 == "FATAL"
    StrCpy $1 $IbexStdErr
  ${ElseIf} $IbexVerbose == "1"
    StrCpy $1 $IbexStdOut
  ${EndIf}
  ${If} $1 != ""
  ${AndIf} $1 != 0
  ${AndIf} $1 != -1
    StrCpy $0 "$0$\r$\n"
    StrLen $2 $0
    System::Call 'kernel32::WriteFile(p r1, m r0, i r2, *i .r3, p 0)'
  ${EndIf}
  Pop $R6
  Pop $3
  Pop $2
  Pop $1
  Pop $0
  Pop $R5
  Pop $R4
FunctionEnd
!macroend

!insertmacro DEFINE_VIBRATO_LOG "" "$PROFILE\.dev-center\logs" "devhome-install.log"
!insertmacro DEFINE_VIBRATO_LOG "un." "$PROFILE\.dev-center\logs" "devhome-uninstall.log"

!macro VLOG LEVEL MSG
  Push `${MSG}`
  Push `${LEVEL}`
  Call IbexLogWrite
!macroend

!macro VUNLOG LEVEL MSG
  Push `${MSG}`
  Push `${LEVEL}`
  Call un.IbexLogWrite
!macroend

Section "Install"
  Call IbexLogInit
  !insertmacro VLOG "INF" "Start install ${PRODUCT_NAME} ${PRODUCT_VERSION} instdir=$INSTDIR"
  ; Resolve native 64-bit PowerShell under WOW64 so Get-Process reads 64-bit executable paths.
  StrCpy $R9 "$SYSDIR\WindowsPowerShell\v1.0\powershell.exe"
  IfFileExists "$WINDIR\Sysnative\WindowsPowerShell\v1.0\powershell.exe" 0 +2
  StrCpy $R9 "$WINDIR\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
  ; Stop running processes launched from $INSTDIR and wait for executable file handles to release.
  System::Call 'Kernel32::SetEnvironmentVariable(t "IBEX_INSTDIR", t "$INSTDIR")'
  nsExec::ExecToStack /TIMEOUT=30000 `"$R9" -NoProfile -InputFormat None -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -Command "$$d=$$env:IBEX_INSTDIR; if ($$d -and (Test-Path -LiteralPath $$d)) { $$p=[IO.Path]::GetFullPath($$d).TrimEnd([char]92)+[char]92; $$procs=@(Get-Process | Where-Object { $$_.Id -ne $$PID -and $$_.Path -and [IO.Path]::GetFullPath($$_.Path).StartsWith($$p,[StringComparison]::OrdinalIgnoreCase) }); if ($$procs.Count -gt 0) { $$procs | Stop-Process -Force -ErrorAction SilentlyContinue; $$procs | Wait-Process -Timeout 5 -ErrorAction SilentlyContinue }; $$exe=Join-Path $$p 'DevHome.exe'; for ($$i=0; $$i -lt 10 -and (Test-Path -LiteralPath $$exe); $$i++) { try { $$s=[IO.File]::Open($$exe,'Open','ReadWrite','None'); $$s.Close(); break } catch { Start-Sleep -Milliseconds 250 } } }"`
  Pop $0
  Pop $1
  !insertmacro VLOG "INF" "stop-procs exit=$0"
  ${If} $0 != 0
    !insertmacro VLOG "ERR" "stop-procs failed (exit=$0): $1"
  ${ElseIf} $1 != ""
    !insertmacro VLOG "INF" "stop-procs output: $1"
  ${EndIf}
  SetOverwrite on
  SetOutPath "$INSTDIR"
  ; Safe rename-aside + retry extraction so silent upgrades never skip a locked DevHome.exe.
  Delete "$INSTDIR\DevHome.exe.old"
  ${If} ${FileExists} "$INSTDIR\DevHome.exe"
    Delete "$INSTDIR\DevHome.exe"
    ${If} ${FileExists} "$INSTDIR\DevHome.exe"
      !insertmacro VLOG "INF" "DevHome.exe locked; renaming to DevHome.exe.old"
      Rename "$INSTDIR\DevHome.exe" "$INSTDIR\DevHome.exe.old"
    ${EndIf}
  ${EndIf}
  ClearErrors
  File "${PAYLOAD_DIR}\DevHome.exe"
  ${If} ${Errors}
    !insertmacro VLOG "ERR" "DevHome.exe write failed; retrying after 1s"
    Sleep 1000
    ClearErrors
    File "${PAYLOAD_DIR}\DevHome.exe"
  ${EndIf}
  ${If} ${Errors}
    !insertmacro VLOG "FATAL" "Failed to write DevHome.exe (file locked); exit=5"
    SetErrorLevel 5
    Abort "Failed to write DevHome.exe (file locked)"
  ${EndIf}
  Delete /REBOOTOK "$INSTDIR\DevHome.exe.old"
  !insertmacro VLOG "INF" "Wrote DevHome.exe"
  Delete "$INSTDIR\helpersd.exe.old"
  ${If} ${FileExists} "$INSTDIR\helpersd.exe"
    Delete "$INSTDIR\helpersd.exe"
    ${If} ${FileExists} "$INSTDIR\helpersd.exe"
      !insertmacro VLOG "INF" "helpersd.exe locked; renaming to helpersd.exe.old"
      Rename "$INSTDIR\helpersd.exe" "$INSTDIR\helpersd.exe.old"
    ${EndIf}
  ${EndIf}
  ClearErrors
  File /nonfatal "${PAYLOAD_DIR}\helpersd.exe"
  ${If} ${Errors}
    !insertmacro VLOG "ERR" "helpersd.exe write failed; retrying after 1s"
    Sleep 1000
    ClearErrors
    File /nonfatal "${PAYLOAD_DIR}\helpersd.exe"
  ${EndIf}
  ${If} ${Errors}
    !insertmacro VLOG "FATAL" "Failed to write helpersd.exe (file locked); exit=5"
    SetErrorLevel 5
    Abort "Failed to write helpersd.exe (file locked)"
  ${EndIf}
  Delete /REBOOTOK "$INSTDIR\helpersd.exe.old"
  !insertmacro VLOG "INF" "Wrote helpersd.exe"
  Delete "$INSTDIR\reload.exe.old"
  ${If} ${FileExists} "$INSTDIR\reload.exe"
    Delete "$INSTDIR\reload.exe"
    ${If} ${FileExists} "$INSTDIR\reload.exe"
      !insertmacro VLOG "INF" "reload.exe locked; renaming to reload.exe.old"
      Rename "$INSTDIR\reload.exe" "$INSTDIR\reload.exe.old"
    ${EndIf}
  ${EndIf}
  File /nonfatal "${PAYLOAD_DIR}\reload.exe"
  Delete /REBOOTOK "$INSTDIR\reload.exe.old"
  !insertmacro VLOG "INF" "Wrote reload.exe"
  Delete "$INSTDIR\DevRouter.exe.old"
  ${If} ${FileExists} "$INSTDIR\DevRouter.exe"
    Delete "$INSTDIR\DevRouter.exe"
    ${If} ${FileExists} "$INSTDIR\DevRouter.exe"
      !insertmacro VLOG "INF" "DevRouter.exe locked; renaming to DevRouter.exe.old"
      Rename "$INSTDIR\DevRouter.exe" "$INSTDIR\DevRouter.exe.old"
    ${EndIf}
  ${EndIf}
  File /nonfatal "${PAYLOAD_DIR}\DevRouter.exe"
  Delete /REBOOTOK "$INSTDIR\DevRouter.exe.old"
  !insertmacro VLOG "INF" "Wrote DevRouter.exe"
  File /nonfatal "${PAYLOAD_DIR}\update-config.kdl"
  File /nonfatal "${PAYLOAD_DIR}\devhome.ico"
  File /nonfatal "${PAYLOAD_DIR}\devhome-legacy.ico"
  File /nonfatal "${PAYLOAD_DIR}\vibrato.ico"
  File /nonfatal "${PAYLOAD_DIR}\LICENSE"
  File /nonfatal "${PAYLOAD_DIR}\fallback-tools.json"
  File /nonfatal "${PAYLOAD_DIR}\fallback-advisor.kdl"
  File /nonfatal "${PAYLOAD_DIR}\fallback-advisor.json"
  File /nonfatal "${PAYLOAD_DIR}\distro-guide.kdl"
  File /nonfatal "${PAYLOAD_DIR}\content-types.kdl"
  SetOutPath "$INSTDIR\languages"
  File /nonfatal "${PAYLOAD_DIR}\languages\*.kdl"
  SetOutPath "$INSTDIR\fonts"
  File /nonfatal "${PAYLOAD_DIR}\fonts\*.ttf"
  File /nonfatal "${PAYLOAD_DIR}\fonts\OFL.txt"
  SetOutPath "$INSTDIR"
  ; Clean up stale binaries from legacy DevCentr / Vibrato installs on upgrade.
  Delete "$INSTDIR\DevCentr.exe"
  Delete "$INSTDIR\Vibrato.exe"
  Delete "$INSTDIR\libfreetype-6.dll"
  RMDir /r "$INSTDIR\ui"

  ; Remove legacy Start Menu folders/shortcuts from earlier installs.
  Delete "$SMPROGRAMS\DevCentr Vibrato\DevCentr Vibrato.lnk"
  RMDir "$SMPROGRAMS\DevCentr Vibrato"
  Delete "$SMPROGRAMS\${PRODUCT_SHORT_NAME}\${PRODUCT_SHORT_NAME}.lnk"
  Delete "$SMPROGRAMS\DevCentr Home.lnk"
  Delete "$SMPROGRAMS\DevCentr Home\DevCentr Home.lnk"
  RMDir "$SMPROGRAMS\DevCentr Home"

  CreateDirectory "$SMPROGRAMS\${PRODUCT_SHORT_NAME}"
  Delete "$SMPROGRAMS\${PRODUCT_SHORT_NAME}\${PRODUCT_NAME}.lnk"
  CreateShortCut "$SMPROGRAMS\${PRODUCT_SHORT_NAME}\${PRODUCT_NAME}.lnk" "$INSTDIR\DevHome.exe" "" "$INSTDIR\devhome.ico" 0 SW_SHOWNORMAL "" "DevCentr - Development Orchestration Suite and ecosystem launcher"
  System::Call 'shell32::SHChangeNotify(i 0x00002000, i 0x0005, w "$INSTDIR\DevHome.exe", i 0)'
  System::Call 'shell32::SHChangeNotify(i 0x00002000, i 0x0005, w "$SMPROGRAMS\${PRODUCT_SHORT_NAME}\${PRODUCT_NAME}.lnk", i 0)'
  System::Call 'shell32::SHChangeNotify(i 0x00001000, i 0x0005, w "$SMPROGRAMS\${PRODUCT_SHORT_NAME}", i 0)'
  System::Call 'shell32::SHChangeNotify(i 0x00001000, i 0x0005, w "$SMPROGRAMS", i 0)'
  System::Call 'shell32::SHChangeNotify(i 0x08000000, i 0x0000, i 0, i 0)'

  ; Remove stale legacy HKCU Uninstall entries from old DevCentr 0.1.x / DevCentr Home installs.
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\DevCentr"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\DevCentr Home"

  WriteUninstaller "$INSTDIR\Uninstall.exe"
  ${If} $IbexIsAllUsers == "1"
    DeleteRegKey HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\DevCentr"
    DeleteRegKey HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\DevCentr Home"
    WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "DisplayName" "${PRODUCT_NAME}"
    WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "DisplayVersion" "${PRODUCT_VERSION}"
    WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "Publisher" "${PRODUCT_PUBLISHER}"
    WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "URLInfoAbout" "https://devcentr.org/devhome"
    WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "UninstallString" '"$INSTDIR\Uninstall.exe"'
    WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
    WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "DisplayIcon" "$INSTDIR\devhome.ico,0"
    WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "InstallLocation" "$INSTDIR"
    WriteRegDWORD HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "NoModify" 1
    WriteRegDWORD HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "NoRepair" 1
    WriteRegStr HKLM "Software\Classes\devcentr" "" "URL:DevCentr Protocol"
    WriteRegStr HKLM "Software\Classes\devcentr" "URL Protocol" ""
    WriteRegStr HKLM "Software\Classes\devcentr\shell\open\command" "" '"$INSTDIR\DevHome.exe" "%1"'
    WriteRegStr HKLM "Software\Classes\vibrato" "" "URL:DevCentr Protocol"
    WriteRegStr HKLM "Software\Classes\vibrato" "URL Protocol" ""
    WriteRegStr HKLM "Software\Classes\vibrato\shell\open\command" "" '"$INSTDIR\DevHome.exe" "%1"'
    WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\App Paths\DevHome.exe" "" "$INSTDIR\DevHome.exe"
    WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\App Paths\DevHome.exe" "Path" "$INSTDIR"
    WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\App Paths\DevCentr.exe" "" "$INSTDIR\DevHome.exe"
    WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\App Paths\DevCentr.exe" "Path" "$INSTDIR"
    WriteRegStr HKLM "Software\${PRODUCT_PUBLISHER}\${PRODUCT_NAME}" "InstallDir" "$INSTDIR"
  ${Else}
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "DisplayName" "${PRODUCT_NAME}"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "DisplayVersion" "${PRODUCT_VERSION}"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "Publisher" "${PRODUCT_PUBLISHER}"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "URLInfoAbout" "https://devcentr.org/devhome"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "UninstallString" '"$INSTDIR\Uninstall.exe"'
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "DisplayIcon" "$INSTDIR\devhome.ico,0"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "InstallLocation" "$INSTDIR"
    WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "NoModify" 1
    WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}" \
      "NoRepair" 1
    ; Deep-link URL protocols: devcentr:// (alias vibrato://) -> "$INSTDIR\DevHome.exe" "%1"
    WriteRegStr HKCU "Software\Classes\devcentr" "" "URL:DevCentr Protocol"
    WriteRegStr HKCU "Software\Classes\devcentr" "URL Protocol" ""
    WriteRegStr HKCU "Software\Classes\devcentr\shell\open\command" "" '"$INSTDIR\DevHome.exe" "%1"'
    WriteRegStr HKCU "Software\Classes\vibrato" "" "URL:DevCentr Protocol"
    WriteRegStr HKCU "Software\Classes\vibrato" "URL Protocol" ""
    WriteRegStr HKCU "Software\Classes\vibrato\shell\open\command" "" '"$INSTDIR\DevHome.exe" "%1"'
    ; App Paths aliases so Start Menu search and Run match both DevHome and DevCentr.
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\App Paths\DevHome.exe" "" "$INSTDIR\DevHome.exe"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\App Paths\DevHome.exe" "Path" "$INSTDIR"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\App Paths\DevCentr.exe" "" "$INSTDIR\DevHome.exe"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\App Paths\DevCentr.exe" "Path" "$INSTDIR"
    WriteRegStr HKCU "Software\${PRODUCT_PUBLISHER}\${PRODUCT_NAME}" "InstallDir" "$INSTDIR"
  ${EndIf}
  !insertmacro VLOG "INF" "Install complete (exit=0)"
SectionEnd

Section "Uninstall"
  Call un.IbexLogInit
  !insertmacro VUNLOG "INF" "Start uninstall ${PRODUCT_NAME} ${PRODUCT_VERSION} instdir=$INSTDIR"
  StrCpy $R9 "$SYSDIR\WindowsPowerShell\v1.0\powershell.exe"
  IfFileExists "$WINDIR\Sysnative\WindowsPowerShell\v1.0\powershell.exe" 0 +2
  StrCpy $R9 "$WINDIR\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
  System::Call 'Kernel32::SetEnvironmentVariable(t "IBEX_INSTDIR", t "$INSTDIR")'
  nsExec::ExecToStack /TIMEOUT=25000 `"$R9" -NoProfile -InputFormat None -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -Command "$$d=$$env:IBEX_INSTDIR; if ($$d -and (Test-Path -LiteralPath $$d)) { $$p=[IO.Path]::GetFullPath($$d).TrimEnd([char]92)+[char]92; $$procs=@(Get-Process | Where-Object { $$_.Id -ne $$PID -and $$_.Path -and [IO.Path]::GetFullPath($$_.Path).StartsWith($$p,[StringComparison]::OrdinalIgnoreCase) }); if ($$procs.Count -gt 0) { $$procs | Stop-Process -Force -ErrorAction SilentlyContinue; $$procs | Wait-Process -Timeout 2 -ErrorAction SilentlyContinue } }"`
  Pop $0
  Pop $1
  !insertmacro VUNLOG "INF" "stop-procs exit=$0"
  Delete "$SMPROGRAMS\${PRODUCT_SHORT_NAME}\${PRODUCT_NAME}.lnk"
  Delete "$SMPROGRAMS\${PRODUCT_SHORT_NAME}\${PRODUCT_SHORT_NAME}.lnk"
  RMDir "$SMPROGRAMS\${PRODUCT_SHORT_NAME}"
  Delete "$SMPROGRAMS\${PRODUCT_NAME}\${PRODUCT_NAME}.lnk"
  RMDir "$SMPROGRAMS\${PRODUCT_NAME}"
  Delete "$SMPROGRAMS\DevCentr Home.lnk"
  Delete "$SMPROGRAMS\DevCentr Home\DevCentr Home.lnk"
  RMDir "$SMPROGRAMS\DevCentr Home"
  Delete "$SMPROGRAMS\DevCentr Vibrato\DevCentr Vibrato.lnk"
  RMDir "$SMPROGRAMS\DevCentr Vibrato"
  System::Call 'shell32::SHChangeNotify(i 0x00001000, i 0x0005, w "$SMPROGRAMS", i 0)'
  System::Call 'shell32::SHChangeNotify(i 0x08000000, i 0x0000, i 0, i 0)'
  Delete "$INSTDIR\Uninstall.exe"
  RMDir /r "$INSTDIR"
  ${If} $IbexIsAllUsers == "1"
    DeleteRegKey HKLM "Software\Microsoft\Windows\CurrentVersion\App Paths\DevHome.exe"
    DeleteRegKey HKLM "Software\Microsoft\Windows\CurrentVersion\App Paths\DevCentr.exe"
    DeleteRegKey HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}"
    DeleteRegKey HKLM "Software\Classes\devcentr"
    DeleteRegKey HKLM "Software\Classes\vibrato"
    DeleteRegKey HKLM "Software\${PRODUCT_PUBLISHER}\${PRODUCT_NAME}"
  ${Else}
    DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\App Paths\DevHome.exe"
    DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\App Paths\DevCentr.exe"
    DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCT_NAME}"
    DeleteRegKey HKCU "Software\Classes\devcentr"
    DeleteRegKey HKCU "Software\Classes\vibrato"
    DeleteRegKey HKCU "Software\${PRODUCT_PUBLISHER}\${PRODUCT_NAME}"
  ${EndIf}
  !insertmacro VUNLOG "INF" "Uninstall complete (exit=0)"
SectionEnd
