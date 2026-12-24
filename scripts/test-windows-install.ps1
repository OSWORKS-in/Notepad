<#
.SYNOPSIS
  Tests the Windows installer in dist\ on a GitHub-hosted Windows PC: installing,
  updating and uninstalling OSNotepad while it is open.

.DESCRIPTION
  Runs after scripts\build-windows.ps1, in the "Windows build" and "Release" jobs:

    1. install, start OSNotepad and wait until its backend answers;
    2. install again over the open app: it is closed, and the notes database and
       the app's secret are still the same ones;
    3. start it again, leave a second backend without a window, and uninstall:
       everything of OSNotepad is closed and deleted, and an Erlang program of
       another app keeps running.

  It stops at the first check that fails, and the job fails with it.

  Only for GitHub's own PCs, which are deleted after the job: it DELETES
  OSNotepad's data. It refuses to run anywhere else.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
  Write-Host "ERROR: This test deletes OSNotepad's notes and users. It runs only on GitHub's own PCs." -ForegroundColor Red
  exit 1
}

$Root = Split-Path -Parent $PSScriptRoot
$Program = Join-Path $env:ProgramFiles 'OSNotepad'
$Data = Join-Path $env:ProgramData 'OSNotepad'
$UserData = Join-Path $env:LOCALAPPDATA 'OSNotepad'
$Database = Join-Path $Data 'notepad.db'
$Secret = Join-Path $Data 'secret_key_base'

function Step([string]$Text) {
  Write-Host ""
  Write-Host "==> $Text" -ForegroundColor Cyan
}

# The programs that run from OSNotepad's folder.
function Get-Running {
  @(Get-CimInstance Win32_Process | Where-Object {
      $_.ExecutablePath -and $_.ExecutablePath.StartsWith("$Program\", 'OrdinalIgnoreCase')
    })
}

function Get-Backends { @(Get-Running | Where-Object { $_.Name -eq 'erl.exe' }) }

# The entry in Settings > Apps.
function Get-AppsEntry {
  @('HKLM:\Software', 'HKLM:\Software\WOW6432Node', 'HKCU:\Software' |
      ForEach-Object { "$_\Microsoft\Windows\CurrentVersion\Uninstall\OSNotepad" } |
      Where-Object { Test-Path -LiteralPath $_ })
}

function Get-Shortcuts {
  $folders = 'CommonPrograms', 'Programs', 'CommonDesktopDirectory', 'DesktopDirectory' |
    ForEach-Object { [Environment]::GetFolderPath($_) } |
    Where-Object { $_ -and (Test-Path -LiteralPath $_) }
  @(Get-ChildItem -LiteralPath $folders -Recurse -Filter '*OSNotepad*.lnk' -ErrorAction SilentlyContinue)
}

# The file's own number on the disk: a new file with the same name has another one.
# (Not its creation time, which Windows can give to a new file of that name.)
function Get-FileId([string]$Path) {
  $id = (& fsutil.exe file queryFileID $Path) -join ' '
  if ($LASTEXITCODE -ne 0) { Fail "Could not read the file ID of '$Path': $id" }
  $id
}

function Fail([string]$Text) {
  Write-Host ""
  Write-Host "::error::$Text"
  Write-Host "Running from ${Program}:"
  Get-Running | ForEach-Object { Write-Host "    $($_.ProcessId) $($_.ExecutablePath)" }
  $log = Join-Path $UserData 'logs\notepad.log'
  if (Test-Path -LiteralPath $log) {
    Write-Host "End of ${log}:"
    Get-Content -LiteralPath $log -Tail 40 | ForEach-Object { Write-Host "    $_" }
  }
  exit 1
}

function Check([bool]$Passed, [string]$Text) {
  if (-not $Passed) { Fail "Not true: $Text" }
  Write-Host "    ok: $Text"
}

function Wait-Until([int]$Seconds, [scriptblock]$Condition) {
  $watch = [Diagnostics.Stopwatch]::StartNew()
  while ($watch.Elapsed.TotalSeconds -lt $Seconds) {
    if (& $Condition) { return $true }
    Start-Sleep -Milliseconds 500
  }
  return [bool](& $Condition)
}

# Runs the installer or the uninstaller without questions and waits for it.
function Invoke-Setup([string]$Exe) {
  $watch = [Diagnostics.Stopwatch]::StartNew()
  $process = Start-Process -FilePath $Exe -ArgumentList '/S' -PassThru
  $null = $process.Handle # without this, ExitCode stays empty
  if (-not $process.WaitForExit(300000)) { Fail "'$Exe' did not finish within 5 minutes." }
  if ($process.ExitCode -ne 0) { Fail "'$Exe' stopped with exit code $($process.ExitCode)." }
  Write-Host "    finished after $([int]$watch.Elapsed.TotalSeconds) seconds"
}

function Start-OSNotepad {
  Start-Process -FilePath (Join-Path $Program 'osnotepad.exe')
  $answers = Wait-Until 120 {
    foreach ($backend in Get-Backends) {
      if (Get-NetTCPConnection -State Listen -OwningProcess $backend.ProcessId -ErrorAction SilentlyContinue) {
        return $true
      }
    }
    return $false
  }
  Check $answers 'OSNotepad started and its backend answers'
  Check (@(Get-Running | Where-Object { $_.Name -eq 'osnotepad.exe' }).Count -eq 1) 'its window program is running'
  Check (Test-Path -LiteralPath $Database) 'the notes database is there'
}

$installers = @(Get-ChildItem -Path (Join-Path $Root 'dist') -Filter 'OSNotepad_*_x64-setup.exe')
if ($installers.Count -ne 1) { Fail "Expected one installer in dist, found $($installers.Count)." }
$Installer = $installers[0].FullName

# --- 1. A new install ---------------------------------------------------------
Step "Installing OSNotepad"
Invoke-Setup $Installer
Check (Test-Path -LiteralPath (Join-Path $Program 'osnotepad.exe')) 'the program is installed'
Check (@(Get-AppsEntry).Count -eq 1) 'it is listed in Settings > Apps'
Check (@(Get-Shortcuts).Count -ge 2) 'its Start-menu shortcuts are there'

Step "Starting it"
Start-OSNotepad

# --- 2. An update while it is open --------------------------------------------
Step "Installing again while it is open"
$databaseId = Get-FileId $Database
$secretHash = (Get-FileHash -LiteralPath $Secret).Hash
Invoke-Setup $Installer
Check (@(Get-Running).Count -eq 0) 'OSNotepad was closed'
Check ((Test-Path -LiteralPath $Database) -and (Get-FileId $Database) -eq $databaseId) 'the notes database was kept'
Check ((Get-FileHash -LiteralPath $Secret).Hash -eq $secretHash) "the app's secret was kept"
Check (Test-Path -LiteralPath (Join-Path $Program 'osnotepad.exe')) 'the program is installed'
# SQLite deletes this file when the database is closed in the normal way.
if (Test-Path -LiteralPath "$Database-wal") {
  Write-Host "::warning::OSNotepad was ended by force: it had not closed its database."
}

# --- 3. Uninstalling while it is open -----------------------------------------
Step "Starting it again, with a second backend that has no window"
Start-OSNotepad

$env:RELEASE_DISTRIBUTION = 'none'
$env:RELEASE_TMP = $env:TEMP
$before = @(Get-Backends).Count
Start-Process -FilePath (Join-Path $Program 'rel\bin\notepad.bat') -ArgumentList 'eval "Process.sleep(:infinity)"' -WindowStyle Hidden
Check (Wait-Until 60 { @(Get-Backends).Count -gt $before }) 'a second backend is running'

# An Erlang program that is not OSNotepad's. The uninstaller must leave it alone.
$other = Start-Process -FilePath (Get-Command erl.exe).Source -ArgumentList '-noshell -eval "timer:sleep(infinity)."' -WindowStyle Hidden -PassThru
Start-Sleep -Seconds 3
Check (-not $other.HasExited) "another app's Erlang program is running"

Step "Uninstalling while it is open"
Check (Test-Path -LiteralPath $UserData) "the Windows user's own OSNotepad folder is there"
Invoke-Setup (Join-Path $Program 'uninstall.exe')
# The uninstaller goes on in a copy of itself in the temp folder.
$null = Wait-Until 120 {
  -not (Test-Path -LiteralPath $Program) -and -not (Test-Path -LiteralPath $Data) -and
  -not (Test-Path -LiteralPath $UserData) -and @(Get-AppsEntry).Count -eq 0
}
Check (@(Get-Running).Count -eq 0) 'no OSNotepad program is running'
Check (-not (Test-Path -LiteralPath $Program)) 'the program folder is gone'
Check (-not (Test-Path -LiteralPath $Data)) 'the data folder is gone'
Check (-not (Test-Path -LiteralPath $UserData)) "the Windows user's own OSNotepad folder is gone"
Check (@(Get-Shortcuts).Count -eq 0) 'the shortcuts are gone'
Check (@(Get-AppsEntry).Count -eq 0) 'it is no longer listed in Settings > Apps'
Check (-not $other.HasExited) "the other app's Erlang program is still running"
Stop-Process -Id $other.Id -Force

Write-Host ""
Write-Host "Installing, updating and uninstalling work while OSNotepad is open." -ForegroundColor Green
