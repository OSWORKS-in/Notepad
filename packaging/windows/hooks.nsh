; Installer hooks for the Windows build (Tauri NSIS, see src-tauri/tauri.windows.conf.json).
;
; After the files are copied, as the administrator who installs:
;   1. make the shared data folder %ProgramData%\OSWORKS Notepad;
;   2. let every Windows user of this PC (BUILTIN\Users, given by its SID so it
;      also works on non-English Windows) read and write the notes database in it;
;   3. make the app's secret (secret_key_base, 64 random bytes in base64) once,
;      readable by those users but changeable only by administrators;
;   4. add the Start-menu shortcut "OSWORKS Notepad Recovery", the support
;      recovery tool (recover-admin.cmd; see docs/support-recovery.md). It asks
;      for administrator rights itself. Uninstalling removes the shortcut.
;
; Uninstalling keeps the folder and its notes, like the Linux package.
;
; Known limit: unlike the Linux "notepad" group, any Windows user of
; the PC can copy the database file itself. See docs/windows-build.md.

!macro NSIS_HOOK_POSTINSTALL
  Push $R9
  Push $R8
  ReadEnvStr $R9 ProgramData
  StrCmp $R9 "" 0 +2
    StrCpy $R9 "C:\ProgramData"
  StrCpy $R9 "$R9\OSWORKS Notepad"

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
  CreateShortCut "$SMPROGRAMS\OSWORKS Notepad Recovery.lnk" "$INSTDIR\recover-admin.cmd" "" "$INSTDIR\osworks-notepad.exe" 0

  Pop $R8
  Pop $R9
!macroend

!macro NSIS_HOOK_PREUNINSTALL
  SetShellVarContext all
  Delete "$SMPROGRAMS\OSWORKS Notepad Recovery.lnk"
!macroend
