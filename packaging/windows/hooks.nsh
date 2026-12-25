; Installer hooks for the Windows build (Tauri NSIS, see src-tauri/tauri.windows.conf.json).
;
; Before anything is changed, by the installer and by the uninstaller: if
; OSNotepad is open, close it (see OSN_CLOSE_APP). Tauri's own check comes after
; this and then finds nothing to close. It asked "Click OK to kill it", tried only
; once, and stopped the uninstall when Windows reported any error.
;
; Before the files are copied: if this PC has the app under its earlier name,
; "OSWORKS Notepad", uninstall that one (it keeps its data) and move its data
; folder to the new name. If the folder cannot be moved, the install stops, so
; that OSNotepad never opens empty while the notes are still in the old folder.
;
; After the files are copied, as the administrator who installs:
;   1. set up OSNotepad's background service (osnotepad-service.exe install, see
;      src-tauri/service). It runs under its own account, NT SERVICE\OSNotepad,
;      and is the only program that opens the notes. It makes the data folder
;      %ProgramData%\OSNotepad and closes it: only that account, Windows itself
;      and administrators can open it. It also makes the app's secret, once. A
;      folder from before the service is closed too, and gets a new secret;
;   2. add the Start-menu shortcut "OSNotepad Recovery", the support
;      recovery tool (recover-admin.cmd, for OSWORKS support). It asks
;      for administrator rights itself. Uninstalling removes the shortcut.
;
; Uninstalling removes the service and deletes the data folder with every note,
; user and automatic backup in it, and OSNotepad's own folder in the local app data
; of every Windows user, like the Linux package. Updating must not, and Tauri's
; installer updates by running the old uninstaller first, without /UPDATE. It then
; runs uninstall.exe where it is, while an uninstall that a person starts runs from
; a renamed copy in the temp folder. So the data is deleted only from such a copy.
; An update only stops the service; the new version then sets it up again.

; 1 to ask before OSNotepad is closed, 0 to close it without a question.
Var OsnAsk
; 1 if OSNotepad goes for good, 0 if this uninstall is a part of an update.
Var OsnForGood

; Sets $R9 to 1 if the program is running, for any Windows user of this PC:
; Windows does not let the file of a running program be opened for writing.
!macro OSN_CHECK_FILE PATH
  ${If} ${FileExists} "${PATH}"
    ClearErrors
    FileOpen $R8 "${PATH}" a
    ${If} ${Errors}
      StrCpy $R9 1
    ${Else}
      FileClose $R8
    ${EndIf}
  ${EndIf}
!macroend

; Waits until OSNotepad is closed, for at most TRIES half seconds. WHAT is "app"
; for the window and its backend, or "all" for the background service too, which
; always runs. Sets $R9 to 0 if they are closed, to 1 if not.
!macro OSN_WAIT_CLOSED WHAT TRIES
  ${For} $R7 1 ${TRIES}
    StrCpy $R9 0
    !insertmacro OSN_CHECK_FILE "$INSTDIR\osnotepad.exe"
    !insertmacro OSN_CHECK_FILE "$INSTDIR\rel\bin\osnotepad-pdf.exe"
    !if "${WHAT}" == "all"
      !insertmacro OSN_CHECK_FILE "$INSTDIR\osnotepad-service.exe"
    !endif
    FindFirst $R6 $R5 "$INSTDIR\rel\erts-*"
    ${DoWhile} $R5 != ""
      !insertmacro OSN_CHECK_FILE "$INSTDIR\rel\$R5\bin\erl.exe"
      !insertmacro OSN_CHECK_FILE "$INSTDIR\rel\$R5\bin\inet_gethost.exe"
      FindNext $R6 $R5
    ${Loop}
    FindClose $R6
    ${If} $R9 = 0
      ${ExitFor}
    ${EndIf}
    Sleep 500
  ${Next}
!macroend

; Closes OSNotepad for every Windows user of this PC and stops its background
; service, or stops with nothing changed.
;   1. If a window is open, ask it to close, like its X button: it then saves, and
;      its backend closes the database. The app gives each of the two 5 seconds
;      (src-tauri/src/main.rs), so wait up to 12.
;   2. If that was not enough, end it. This also reaches the windows of other
;      Windows users, which step 1 cannot.
;   3. Stop the service. It ends the backends that are left. This comes before
;      step 4, because Windows starts a service again that was ended by force.
;   4. End what still runs from the install folder. By folder, not by name:
;      another program may have its own erl.exe. Never uninstall.exe, which may be
;      this very program.
!macro OSN_CLOSE_APP
  Push $R9
  Push $R8
  Push $R7
  Push $R6
  Push $R5

  ; More than one try: a virus scanner may hold the file for a moment.
  !insertmacro OSN_WAIT_CLOSED app 3
  ${If} $R9 = 1
    ${If} $OsnAsk = 1
    ${AndIf} $PassiveMode <> 1
    ${AndIf} $UpdateMode <> 1
      ${IfNot} ${Cmd} `MessageBox MB_OKCANCEL|MB_ICONINFORMATION "OSNotepad is open. Click OK to save and close it, then continue." /SD IDOK IDOK`
        Abort "OSNotepad is still open. Nothing was changed."
      ${EndIf}
    ${EndIf}
    DetailPrint "Closing OSNotepad"
  ${EndIf}

  ${Do}
    ${If} $R9 = 1
      nsExec::Exec /TIMEOUT=10000 '"$SYSDIR\taskkill.exe" /IM osnotepad.exe'
      Pop $R8
      !insertmacro OSN_WAIT_CLOSED app 24
    ${EndIf}
    ${If} $R9 = 1
      nsExec::Exec /TIMEOUT=10000 '"$SYSDIR\taskkill.exe" /F /T /IM osnotepad.exe'
      Pop $R8
    ${EndIf}

    ${If} ${FileExists} "$INSTDIR\osnotepad-service.exe"
      nsExec::ExecToLog '"$INSTDIR\osnotepad-service.exe" stop'
      Pop $R8
    ${EndIf}
    !insertmacro OSN_WAIT_CLOSED all 3

    ${If} $R9 = 1
      System::Call 'kernel32::SetEnvironmentVariable(t "OSN_DIR", t "$INSTDIR\")'
      nsExec::Exec /TIMEOUT=30000 `powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "Get-CimInstance Win32_Process | Where-Object { $$_.ExecutablePath -and $$_.Name -ne 'uninstall.exe' -and $$_.ExecutablePath.StartsWith($$env:OSN_DIR, 'OrdinalIgnoreCase') } | ForEach-Object { Stop-Process -Id $$_.ProcessId -Force }"`
      Pop $R8
      !insertmacro OSN_WAIT_CLOSED all 10
    ${EndIf}

    ${If} $R9 = 0
      ${ExitDo}
    ${EndIf}
    ${IfNot} ${Cmd} `MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "OSNotepad could not be closed. Close it, or restart the PC, then try again." /SD IDCANCEL IDRETRY`
      Abort "OSNotepad could not be closed. Nothing was changed."
    ${EndIf}
  ${Loop}

  Pop $R5
  Pop $R6
  Pop $R7
  Pop $R8
  Pop $R9
!macroend

; Once OSNotepad is closed. Tauri's check, which comes next, stops for any program
; that has this file open, also a file manager or a virus scanner. The file is
; about to be deleted or replaced anyway; without it that check has nothing to find.
!macro OSN_DELETE_PROGRAM
  Delete "$INSTDIR\osnotepad.exe"
!macroend

!macro NSIS_HOOK_PREINSTALL
  StrCpy $OsnAsk 1
  !insertmacro OSN_CLOSE_APP

  Push $R9
  Push $R8
  Push $R7

  ReadRegStr $R9 SHCTX "${WINDOWSUNINSTKEY}\OSWORKS Notepad" "UninstallString"
  ${If} $R9 != ""
    ; Written with quotes around it; "_?=" takes the folder without them.
    ReadRegStr $R8 SHCTX "${WINDOWSUNINSTKEY}\OSWORKS Notepad" "InstallLocation"
    StrCpy $R8 $R8 "" 1
    StrCpy $R8 $R8 -1
    DetailPrint "Removing the earlier version, OSWORKS Notepad"
    ClearErrors
    ExecWait '$R9 /S _?=$R8' $R7
    ${If} ${Errors}
    ${OrIf} $R7 <> 0
      MessageBox MB_ICONSTOP "The earlier version, OSWORKS Notepad, could not be removed. Close it, uninstall it in Settings > Apps (your notes are kept), then run this installer again." /SD IDOK
      Abort
    ${EndIf}
    ; Run in place, it cannot delete itself or its folder.
    Delete "$R8\uninstall.exe"
    RMDir "$R8"
  ${EndIf}

  ReadEnvStr $R9 ProgramData
  StrCmp $R9 "" 0 +2
    StrCpy $R9 "C:\ProgramData"
  ${If} ${FileExists} "$R9\OSWORKS Notepad\*.*"
  ${AndUnless} ${FileExists} "$R9\OSNotepad\*.*"
    ClearErrors
    Rename "$R9\OSWORKS Notepad" "$R9\OSNotepad"
    ${If} ${Errors}
      MessageBox MB_ICONSTOP "The notes in $R9\OSWORKS Notepad could not be moved, and were left as they are. Close OSNotepad for every user of this PC, then run this installer again." /SD IDOK
      Abort
    ${EndIf}
  ${EndIf}

  !insertmacro OSN_DELETE_PROGRAM

  Pop $R7
  Pop $R8
  Pop $R9
!macroend

!macro NSIS_HOOK_POSTINSTALL
  Push $R9
  Push $R8

  ; Without the service OSNotepad does not start, and the notes may be in a folder
  ; that is still open: the install did not succeed.
  DetailPrint "Setting up OSNotepad's background service"
  nsExec::ExecToStack '"$INSTDIR\osnotepad-service.exe" install'
  Pop $R9
  Pop $R8
  ${If} $R9 != "0"
    DetailPrint "$R8"
    MessageBox MB_ICONSTOP "OSNotepad's background service could not be set up, so OSNotepad cannot start. Restart the PC, then run this installer again. Notes on this PC are kept.$\r$\n$\r$\n$R8" /SD IDOK
    Abort "OSNotepad's background service could not be set up."
  ${EndIf}

  SetShellVarContext all
  CreateShortCut "$SMPROGRAMS\OSNotepad Recovery.lnk" "$INSTDIR\recover-admin.cmd" "" "$INSTDIR\osnotepad.exe" 0

  Pop $R8
  Pop $R9
!macroend

!macro NSIS_HOOK_PREUNINSTALL
  ; A person who chose Uninstall has already answered. Run by the installer as
  ; part of an update, the notes are kept and the person may still be typing: ask.
  StrCpy $OsnAsk 0
  StrCpy $OsnForGood 1
  ${If} $EXEFILE == "uninstall.exe"
  ${OrIf} $EXEDIR == $INSTDIR
    StrCpy $OsnAsk 1
    StrCpy $OsnForGood 0
  ${EndIf}
  ${If} $UpdateMode = 1
    StrCpy $OsnForGood 0
  ${EndIf}
  !insertmacro OSN_CLOSE_APP
  ${If} $OsnForGood = 1
  ${AndIf} ${FileExists} "$INSTDIR\osnotepad-service.exe"
    DetailPrint "Removing OSNotepad's background service"
    Push $R8
    nsExec::ExecToLog '"$INSTDIR\osnotepad-service.exe" remove'
    Pop $R8
    Pop $R8
  ${EndIf}
  !insertmacro OSN_DELETE_PROGRAM

  SetShellVarContext all
  Delete "$SMPROGRAMS\OSNotepad Recovery.lnk"
!macroend

; Deletes a folder. "rd" removes a link inside it, never what the link points to.
; The web view may hold its files for a moment after the app closed: try again.
!macro OSN_DELETE_FOLDER PATH
  ${For} $R5 1 5
    ${IfNot} ${FileExists} "${PATH}\*.*"
      ${ExitFor}
    ${EndIf}
    ${If} $R5 > 1
      Sleep 1000
    ${EndIf}
    nsExec::Exec '"$SYSDIR\cmd.exe" /d /c rd /s /q "${PATH}"'
    Pop $R4
  ${Next}
!macroend

; Deletes working folders that a crash left in a user's temp folder.
!macro OSN_DELETE_TEMP PATTERN
  FindFirst $R3 $R2 "$R6\Temp\${PATTERN}"
  ${DoWhile} $R2 != ""
    !insertmacro OSN_DELETE_FOLDER "$R6\Temp\$R2"
    FindNext $R3 $R2
  ${Loop}
  FindClose $R3
!macroend

!define OSN_PROFILES "SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList"

!macro NSIS_HOOK_POSTUNINSTALL
  ${If} $OsnForGood = 1
    Push $R9
    Push $R8
    Push $R7
    Push $R6
    Push $R5
    Push $R4
    Push $R3
    Push $R2

    ReadEnvStr $R9 ProgramData
    StrCmp $R9 "" 0 +2
      StrCpy $R9 "C:\ProgramData"
    !insertmacro OSN_DELETE_FOLDER "$R9\OSNotepad"

    ; Every Windows user: the window's data (OSNotepad), which in earlier versions
    ; also had the error log, and the window's data under its earlier names.
    SetRegView 64
    StrCpy $R8 0
    ${Do}
      EnumRegKey $R7 HKLM "${OSN_PROFILES}" $R8
      ${If} $R7 == ""
        ${ExitDo}
      ${EndIf}
      IntOp $R8 $R8 + 1
      ReadRegStr $R6 HKLM "${OSN_PROFILES}\$R7" "ProfileImagePath"
      ${If} $R6 != ""
        ExpandEnvStrings $R6 "$R6\AppData\Local"
        !insertmacro OSN_DELETE_FOLDER "$R6\OSNotepad"
        !insertmacro OSN_DELETE_FOLDER "$R6\in.osworks.notepad"
        !insertmacro OSN_DELETE_FOLDER "$R6\in.osworks.notepad-poc"
        !insertmacro OSN_DELETE_TEMP "OSNotepad-export-*"
        !insertmacro OSN_DELETE_TEMP "notepad-export-*"
      ${EndIf}
    ${Loop}

    ; What the installer remembered: the install folder and the language.
    SetShellVarContext all
    DeleteRegKey SHCTX "${MANUPRODUCTKEY}"
    DeleteRegKey /ifempty SHCTX "${MANUKEY}"
    DeleteRegKey HKCU "${MANUPRODUCTKEY}"
    DeleteRegKey /ifempty HKCU "${MANUKEY}"

    Pop $R2
    Pop $R3
    Pop $R4
    Pop $R5
    Pop $R6
    Pop $R7
    Pop $R8
    Pop $R9
  ${EndIf}
!macroend
