@echo off
rem OSWORKS Notepad Recovery: the support recovery tool for Windows.
rem Gives an Admin a temporary password when no Admin can sign in, and signs
rem everyone out. For OSWORKS technical support only.
rem
rem Opened from the Start menu (OSWORKS Notepad Recovery). From an
rem administrator Command Prompt it also takes --user NAME or --new NAME.
setlocal

rem Only someone with this PC's administrator rights may use it (CR-D1).
net session >nul 2>&1
if errorlevel 1 goto elevate

cd /d "%TEMP%"
set "RELEASE_DISTRIBUTION=none"
set "RELEASE_TMP=%TEMP%"
call "%~dp0rel\bin\notepad.bat" eval "Notepad.Release.recover_admin(System.argv())" %*
set "code=%errorlevel%"
echo.
pause
exit /b %code%

:elevate
rem Ask Windows for administrator rights (the UAC prompt) and start again.
set "RECOVERY_CMD=%~f0"
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "try { Start-Process -FilePath $env:RECOVERY_CMD -Verb RunAs -ErrorAction Stop } catch { exit 1 }"
if errorlevel 1 (
  echo OSWORKS Notepad Recovery needs administrator rights. Nothing was changed.
  pause
  exit /b 1
)
exit /b 0
