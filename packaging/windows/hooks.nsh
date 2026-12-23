; Installer hooks for the Windows build (Tauri NSIS, see src-tauri/tauri.windows.conf.json).
;
; Before the files are copied: if this PC has the app under its earlier name,
; "OSWORKS Notepad", uninstall that one (it keeps its data) and move its data
; folder to the new name. If the folder cannot be moved, the install stops, so
; that OSNotepad never opens empty while the notes are still in the old folder.
;
; After the files are copied, as the administrator who installs:
;   1. make the shared data folder %ProgramData%\OSNotepad;
;   2. let every Windows user of this PC (BUILTIN\Users, given by its SID so it
;      also works on non-English Windows) read and write the notes database in it;
;   3. make the app's secret (secret_key_base, 64 random bytes in base64) once,
;      readable by those users but changeable only by administrators;
;   4. add the Start-menu shortcut "OSNotepad Recovery", the support
;      recovery tool (recover-admin.cmd, for OSWORKS support). It asks
;      for administrator rights itself. Uninstalling removes the shortcut.
;
; Uninstalling deletes the data folder with every note, user and automatic
; backup in it, like the Linux package. Updating must not, and Tauri's installer
; updates by running the old uninstaller first, without /UPDATE. It then runs
; uninstall.exe where it is, while an uninstall that a person starts runs from a
; renamed copy in the temp folder. So the data is deleted only from such a copy.
;
; Known limit: unlike the Linux "osnotepad" group, any Windows user of
; the PC can copy the database file itself. See docs/windows-build.md.

!macro NSIS_HOOK_PREINSTALL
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

  Pop $R7
  Pop $R8
  Pop $R9
!macroend

!macro NSIS_HOOK_POSTINSTALL
  Push $R9
  Push $R8
  ReadEnvStr $R9 ProgramData
  StrCmp $R9 "" 0 +2
    StrCpy $R9 "C:\ProgramData"
  StrCpy $R9 "$R9\OSNotepad"

  CreateDirectory "$R9"
  nsExec::ExecToLog 'icacls "$R9" /grant *S-1-5-32-545:(OI)(CI)M'
  Pop $R8

  IfFileExists "$R9\secret_key_base" secret_done 0
    nsExec::ExecToLog `powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$$b = New-Object byte[] 64; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($$b); [IO.File]::WriteAllText('$R9\secret_key_base', [Convert]::ToBase64String($$b))"`
    Pop $R8
    nsExec::ExecToLog 'icacls "$R9\secret_key_base" /inheritance:r /grant *S-1-5-18:F *S-1-5-32-544:F *S-1-5-32-545:R'
    Pop $R8
  secret_done:

  SetShellVarContext all
  CreateShortCut "$SMPROGRAMS\OSNotepad Recovery.lnk" "$INSTDIR\recover-admin.cmd" "" "$INSTDIR\osnotepad.exe" 0

  Pop $R8
  Pop $R9
!macroend

!macro NSIS_HOOK_PREUNINSTALL
  SetShellVarContext all
  Delete "$SMPROGRAMS\OSNotepad Recovery.lnk"
!macroend

!macro NSIS_HOOK_POSTUNINSTALL
  ${If} $UpdateMode <> 1
  ${AndIf} $EXEFILE != "uninstall.exe"
  ${AndIf} $EXEDIR != $INSTDIR
    Push $R9
    ReadEnvStr $R9 ProgramData
    StrCmp $R9 "" 0 +2
      StrCpy $R9 "C:\ProgramData"
    RMDir /r "$R9\OSNotepad"
    Pop $R9
  ${EndIf}
!macroend
