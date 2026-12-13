Unicode true
ManifestDPIAware true
RequestExecutionLevel user
SetCompressor /SOLID lzma

!include "MUI2.nsh"
!include "x64.nsh"

!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\Nearwire"
!define STARTUP_KEY "Software\Microsoft\Windows\CurrentVersion\Run"

Name "Nearwire"
OutFile "${SETUP_OUTPUT}"
InstallDir "$LOCALAPPDATA\Programs\Nearwire"
VIProductVersion "${PRODUCT_VERSION}"
VIAddVersionKey "ProductName" "Nearwire"
VIAddVersionKey "FileDescription" "Nearwire Setup"
VIAddVersionKey "FileVersion" "${PRODUCT_VERSION}"
VIAddVersionKey "ProductVersion" "${DISPLAY_VERSION}"
VIAddVersionKey "CompanyName" "Marcline"
VIAddVersionKey "LegalCopyright" "Marcline"

!define MUI_ICON "${APP_ICON}"
!define MUI_UNICON "${APP_ICON}"
!define MUI_ABORTWARNING
!define MUI_FINISHPAGE_RUN "$INSTDIR\app\nearwire.exe"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Var RunningLock

; Use the same mutex as the Windows runner. Leave a running transfer alone,
; and stop another app or installer instance from starting during the swap.
!macro LockNearwire
  retry:
    System::Call 'kernel32::CreateMutexW(p 0, i 0, w "Local\NearwireDesktop") p.r0 ?e'
    Pop $1
    StrCmp $0 0 lock_error
    StrCmp $1 183 busy
    StrCpy $RunningLock $0
    Goto locked
  busy:
    System::Call 'kernel32::CloseHandle(p r0)'
    MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION \
      "Quit Nearwire from the Windows system tray or close the other Nearwire Setup, then select Retry." \
      /SD IDCANCEL IDRETRY retry
    SetErrorLevel 2
    Abort
  lock_error:
    MessageBox MB_OK|MB_ICONSTOP "Setup could not lock the Nearwire installation." /SD IDOK
    SetErrorLevel 2
    Abort
  locked:
!macroend

Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_OK|MB_ICONSTOP "This package requires 64-bit Windows." /SD IDOK
    SetErrorLevel 2
    Abort
  ${EndIf}
  SetRegView 64
  SetShellVarContext current
  ; A fixed per-user location keeps shortcuts and the sign-in command stable.
  StrCpy $INSTDIR "$LOCALAPPDATA\Programs\Nearwire"
FunctionEnd

Function un.onInit
  SetRegView 64
  SetShellVarContext current
  StrCpy $INSTDIR "$LOCALAPPDATA\Programs\Nearwire"
FunctionEnd

Section "Nearwire"
  !insertmacro LockNearwire
  SetOutPath "$INSTDIR"

  ; Recover if the previous installer exited between the two moves.
  IfFileExists "$INSTDIR\app\nearwire.exe" recover_done
  IfFileExists "$INSTDIR\app.old\nearwire.exe" 0 recover_done
  ClearErrors
  Rename "$INSTDIR\app.old" "$INSTDIR\app"
  IfErrors install_failed
  recover_done:

  RMDir /r "$INSTDIR\app.new"
  RMDir /r "$INSTDIR\app.old"
  ClearErrors
  SetOutPath "$INSTDIR\app.new"
  File /r "${BUNDLE_DIR}\*"
  IfErrors install_failed
  SetOutPath "$INSTDIR"

  IfFileExists "$INSTDIR\app\nearwire.exe" 0 activate
  ClearErrors
  Rename "$INSTDIR\app" "$INSTDIR\app.old"
  IfErrors install_failed
  activate:
    ClearErrors
    Rename "$INSTDIR\app.new" "$INSTDIR\app"
    IfErrors restore
    RMDir /r "$INSTDIR\app.old"

    WriteUninstaller "$INSTDIR\Uninstall.exe"
    CreateShortcut "$SMPROGRAMS\Nearwire.lnk" "$INSTDIR\app\nearwire.exe"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayName" "Nearwire"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${DISPLAY_VERSION}"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "Publisher" "Marcline"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\app\nearwire.exe"
    WriteRegStr HKCU "${UNINSTALL_KEY}" "UninstallString" '$\"$INSTDIR\Uninstall.exe$\"'
    WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoModify" 1
    WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoRepair" 1
    StrCpy $0 $RunningLock
    System::Call 'kernel32::CloseHandle(p r0)'
    Goto done

  restore:
    IfFileExists "$INSTDIR\app.old\nearwire.exe" 0 install_failed
    Rename "$INSTDIR\app.old" "$INSTDIR\app"
  install_failed:
    SetOutPath "$INSTDIR"
    RMDir /r "$INSTDIR\app.new"
    MessageBox MB_OK|MB_ICONSTOP "Nearwire Setup could not install the application files." /SD IDOK
    SetErrorLevel 2
    Abort
  done:
SectionEnd

Section "Uninstall"
  !insertmacro LockNearwire
  SetOutPath "$TEMP"
  ClearErrors
  IfFileExists "$INSTDIR\app\*.*" 0 +2
    RMDir /r "$INSTDIR\app"
  IfFileExists "$INSTDIR\app.new\*.*" 0 +2
    RMDir /r "$INSTDIR\app.new"
  IfFileExists "$INSTDIR\app.old\*.*" 0 +2
    RMDir /r "$INSTDIR\app.old"
  IfErrors uninstall_failed
  ReadRegStr $0 HKCU "${STARTUP_KEY}" "Nearwire"
  StrCmp $0 '$\"$INSTDIR\app\nearwire.exe$\" --startup' 0 +2
    DeleteRegValue HKCU "${STARTUP_KEY}" "Nearwire"
  DeleteRegKey HKCU "${UNINSTALL_KEY}"
  Delete "$SMPROGRAMS\Nearwire.lnk"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
  Goto finished
  uninstall_failed:
    MessageBox MB_OK|MB_ICONSTOP "Nearwire Setup could not remove the application files." /SD IDOK
    SetErrorLevel 2
    Abort
  finished:
SectionEnd
