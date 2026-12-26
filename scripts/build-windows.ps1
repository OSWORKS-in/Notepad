<#
.SYNOPSIS
  Builds the Windows installer of OSNotepad ("osnotepad_<version>_x64-setup.exe").

.DESCRIPTION
  Run on Windows 10 or 11 (x64), from any folder, in PowerShell 5.1 or 7:

      powershell -ExecutionPolicy Bypass -File scripts\build-windows.ps1

  It checks the tools, loads the Visual Studio C++ build environment (bcrypt_elixir
  builds a native library with it), builds the Elixir release and the Tauri window,
  and puts the installer in dist\. It stops at the first step that fails.

  Needs: Erlang/OTP 27, Elixir 1.19, Rust (MSVC toolchain), the Tauri CLI v2
  (cargo install tauri-cli --version "^2" --locked) and Visual Studio 2022 Build
  Tools with "Desktop development with C++". See docs/windows-build.md.

.PARAMETER SkipClean
  Keep the previous build's assets and release (faster; for a rebuild after a
  small change).
#>
[CmdletBinding()]
param(
  [switch]$SkipClean
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

function Step([string]$Text) {
  Write-Host ""
  Write-Host "==> $Text" -ForegroundColor Cyan
}

function Fail([string]$Text) {
  Write-Host ""
  Write-Host "ERROR: $Text" -ForegroundColor Red
  exit 1
}

# Runs a native program and stops when it fails ($ErrorActionPreference does not
# cover exit codes of native programs in Windows PowerShell 5.1).
function Run([string]$Exe, [string[]]$Arguments) {
  Write-Host "    $Exe $($Arguments -join ' ')" -ForegroundColor DarkGray
  & $Exe @Arguments
  if ($LASTEXITCODE -ne 0) { Fail "'$Exe $($Arguments -join ' ')' failed (exit code $LASTEXITCODE)." }
}

function Need([string]$Command, [string]$Hint) {
  if (-not (Get-Command $Command -ErrorAction SilentlyContinue)) {
    Fail "'$Command' was not found. $Hint"
  }
}

# --- 1. Tools -----------------------------------------------------------------
Step "Checking the build tools"

if (-not [Environment]::Is64BitOperatingSystem) { Fail "A 64-bit Windows is needed." }

Need "erl" "Install Erlang/OTP 27 (https://www.erlang.org/downloads) and add its bin folder to PATH."
Need "elixir" "Install Elixir 1.19 for OTP 27 (https://elixir-lang.org/install.html#windows)."
Need "mix" "Install Elixir 1.19 for OTP 27 (https://elixir-lang.org/install.html#windows)."
Need "cargo" "Install Rust with rustup (https://rustup.rs), MSVC toolchain."

# elixir is a .bat file, so cmd.exe reads its arguments: code such as
# -e "IO.write(...)" breaks on the brackets. `elixir --version` needs no code
# and prints both versions, e.g. "Erlang/OTP 27 [erts-15.2] ..." and
# "Elixir 1.19.5 (compiled with Erlang/OTP 27)".
$versionText = @(& elixir --version) -join "`n"
if ($versionText -notmatch 'Erlang/OTP (\d+)') { Fail "Could not read the Erlang/OTP version from 'elixir --version':`n$versionText" }
$otp = [int]$Matches[1]
if ($otp -lt 27) { Fail "Erlang/OTP 27 or later is needed (found $otp)." }
Write-Host "    Erlang/OTP $otp"

if ($versionText -notmatch 'Elixir (\d+\.\d+\.\d+)') { Fail "Could not read the Elixir version from 'elixir --version':`n$versionText" }
$elixirVersion = $Matches[1]
if (-not ($elixirVersion -match '^1\.(19|[2-9]\d)\.')) { Fail "Elixir 1.19 or later is needed (found $elixirVersion)." }
Write-Host "    Elixir $elixirVersion"

$rustHost = (& rustc -vV | Select-String '^host:').ToString()
if ($rustHost -notmatch 'x86_64-pc-windows-msvc') {
  Fail "Rust's default toolchain must be x86_64-pc-windows-msvc (found '$rustHost'). Run: rustup default stable-x86_64-pc-windows-msvc"
}
Write-Host "    $(& rustc --version)"

# Windows PowerShell 5.1 turns a native program's error output into an
# exception under 'Stop', so ask inside try.
$tauriVersion = $null
try { $tauriVersion = & cargo tauri --version 2>$null } catch { }
if ($LASTEXITCODE -ne 0 -or -not ($tauriVersion -match 'tauri-cli 2\.')) {
  Fail "The Tauri CLI v2 was not found. Run: cargo install tauri-cli --version ""^2"" --locked"
}
Write-Host "    $tauriVersion"

# --- 2. Visual Studio C++ environment -----------------------------------------
Step "Loading the Visual Studio C++ build environment"

if (Get-Command cl.exe -ErrorAction SilentlyContinue) {
  Write-Host "    Already loaded (cl.exe is on PATH)."
} else {
  $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
  if (-not (Test-Path $vswhere)) {
    Fail "Visual Studio 2022 Build Tools were not found. Install them with the 'Desktop development with C++' workload (https://visualstudio.microsoft.com/visual-cpp-build-tools/)."
  }
  $vsPath = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
  if (-not $vsPath) {
    Fail "Visual Studio is installed without the C++ tools. Add the 'Desktop development with C++' workload in the Visual Studio Installer."
  }
  $devShell = Join-Path $vsPath "Common7\Tools\Launch-VsDevShell.ps1"
  if (-not (Test-Path $devShell)) { Fail "Launch-VsDevShell.ps1 was not found in $vsPath." }
  # It changes the folder to the user's source folder; come back afterwards.
  & $devShell -Arch amd64 -HostArch amd64 -SkipAutomaticLocation | Out-Null
  Set-Location $Root
  Need "cl.exe" "The Visual Studio C++ environment did not load."
  Need "nmake.exe" "The Visual Studio C++ environment did not load."
  Write-Host "    Loaded from $vsPath"
}

# --- 3. Elixir dependencies ---------------------------------------------------
Step "Preparing the Elixir project"

$env:MIX_ENV = "prod"
$env:NOTEPAD_DB = "sqlite"

if (-not $SkipClean) {
  foreach ($path in @("priv\static\assets", "priv\static\cache_manifest.json", "src-tauri\target\rel")) {
    if (Test-Path $path) {
      Write-Host "    Removing $path"
      Remove-Item -Recurse -Force $path
    }
  }
}

Run "mix" @("local.hex", "--force", "--if-missing")
Run "mix" @("local.rebar", "--force", "--if-missing")
Run "mix" @("deps.get", "--only", "prod")
Run "mix" @("assets.setup")

# --- 4. Build -----------------------------------------------------------------
# Tauri runs the release build itself first (beforeBuildCommand in
# src-tauri\tauri.windows.conf.json), then bundles it with the window.
Step "Building the release and the installer (this takes a while)"

Push-Location "src-tauri"
try {
  Run "cargo" @("tauri", "build", "--bundles", "nsis")
} finally {
  Pop-Location
}

# --- 5. Result ----------------------------------------------------------------
Step "Collecting the installer"

$setup = Get-ChildItem "src-tauri\target\release\bundle\nsis\*-setup.exe" -ErrorAction SilentlyContinue |
  Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $setup) { Fail "The build finished but no *-setup.exe was found in src-tauri\target\release\bundle\nsis." }

New-Item -ItemType Directory -Force -Path "dist" | Out-Null
# Tauri names the file after the app (OSNotepad_...); all installers are shipped
# in lowercase, like the Linux package. Windows sees both spellings as one file
# and would keep the old one, so an earlier build of this version goes first.
$out = Join-Path (Resolve-Path "dist") $setup.Name.ToLowerInvariant()
if (Test-Path -LiteralPath $out) { Remove-Item -LiteralPath $out -Force }
Copy-Item $setup.FullName $out -Force

$size = "{0:N1} MB" -f ((Get-Item $out).Length / 1MB)
Write-Host ""
Write-Host "Done: $out ($size)" -ForegroundColor Green
Write-Host "Install it by double-clicking it (administrator rights are asked once)."
