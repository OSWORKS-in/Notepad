# OSNotepad on Windows

OSNotepad's main target is aBCOS (Debian 13 with Xfce), shipped as a `.deb`. The same app is also built as a Windows
installer, `OSNotepad_<version>_x64-setup.exe`, for Windows 10 and 11 on 64-bit PCs. This page explains how to
build it, how to install it, where it keeps its data, and how it differs from the Linux package.

## 1. Build the installer

There are two ways to build it. Both give the same file.

### On GitHub (no Windows PC needed)

1. Push the branch to GitHub.
2. Open the repository's **Actions** tab and choose **Windows build** on the left.
3. Click **Run workflow**, pick the branch, and click **Run workflow** again.
4. When the run finishes (about 20–40 minutes the first time, less after that), open it and download
   **notepad-windows** under *Artifacts*. It is a zip that holds the setup `.exe`.

The workflow (`.github/workflows/windows.yml`) only runs when started this way. It runs the same script as below on a
GitHub-hosted Windows Server 2022 machine. It then tests the installer there (`scripts/test-windows-install.ps1`): it
installs, updates and uninstalls OSNotepad while it is open. If a check fails, the run fails and gives no setup file. The
test deletes OSNotepad's data, so it refuses to run on any other PC.

### On a Windows PC

Install these once:

| Tool | Version | Where |
|---|---|---|
| Erlang/OTP | 27 | <https://www.erlang.org/downloads> (add its `bin` folder to `PATH`) |
| Elixir | 1.19, built for OTP 27 | <https://elixir-lang.org/install.html#windows> |
| Rust | stable, `x86_64-pc-windows-msvc` toolchain | <https://rustup.rs> |
| Tauri CLI | 2.x | `cargo install tauri-cli --version "^2" --locked` |
| Visual Studio 2022 Build Tools | with **Desktop development with C++** | <https://visualstudio.microsoft.com/visual-cpp-build-tools/> |

Then, in PowerShell, from the project folder:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build-windows.ps1
```

The script (`scripts/build-windows.ps1`):

1. checks every tool above and says what to install if one is missing;
2. loads the Visual Studio C++ environment (the password hashing library, `bcrypt_elixir`, is compiled with it, and it
   has the Visual C++ runtime described below);
3. removes the previous build's assets and release, then fetches the Elixir dependencies (`MIX_ENV=prod`, SQLite);
4. runs `cargo tauri build --bundles nsis`. Tauri first builds the Elixir release
   (`src-tauri/tauri.windows.conf.json`), then the window, then the installer;
5. copies the installer to `dist\` and prints its path and size.

It stops at the first step that fails. Add `-SkipClean` to keep the previous build's files for a faster rebuild.

**The Visual C++ runtime.** The Erlang VM, the native libraries and the PDF tool need three Microsoft files that are not
part of Windows: `vcruntime140.dll`, `vcruntime140_1.dll` and `msvcp140.dll`. The release step `copy_vc_runtime` in
`mix.exs` takes them from the folder Visual Studio has for shipping with apps (`VC\Redist\MSVC`) and puts them beside
the programs, in `rel\bin` and `rel\erts-<version>\bin`. OSNotepad then starts on every PC, whether or not it has the
runtime, and the installer changes nothing else on the PC. If the files are not found, the build stops.

## 2. Install

1. Double-click `OSNotepad_<version>_x64-setup.exe`. Windows asks once for administrator rights, because OSNotepad is
   installed for every user of the PC (in `C:\Program Files\OSNotepad`).
2. If the PC has no Microsoft Edge WebView2 Runtime (Windows 11 and up-to-date Windows 10 already have it), the
   installer adds it. This needs the internet once.
3. Start **OSNotepad** from the Start menu. The first person to open it creates the Admin account, exactly as on
   Linux.

Windows SmartScreen may warn that the installer is from an unknown publisher, because the installer is not yet
code-signed. Choose **More info → Run anyway**.

**Updating.** Run the newer installer. If OSNotepad is open, the installer asks once, then saves and closes it. The notes,
users and backups are kept, whichever choice the installer offers about the version already there. If someone else is
signed in to Windows on the same PC with OSNotepad open, ask them to close it first: the installer can only end their
window, and what they typed last may be lost.

**From 0.5.0 or earlier.** Those versions were called "OSWORKS Notepad". The installer removes the old program and moves
its data from `C:\ProgramData\OSWORKS Notepad` to `C:\ProgramData\OSNotepad`. If the data cannot be moved, it says so
and stops, and the notes stay in the old folder.

**To uninstall it:** **Settings → Apps → OSNotepad → Uninstall**. OSNotepad closes by itself if it is open. If it cannot
be closed, the uninstaller says so and offers to try again; until then nothing is deleted. Uninstalling also deletes `C:\ProgramData\OSNotepad`: every
user's notes and account, the activity log and the daily backups. The `OSNotepad` folder in the local app data of every
Windows user (theme, remembered sign-in name, cache and error log) goes too. It cannot be undone, so first save a backup somewhere
else, such as a USB drive. (Running the setup file again and choosing to uninstall there keeps the data, because Windows
cannot tell it apart from an update.)

## 3. Where the data is

| What | Where |
|---|---|
| Notes database, images, daily backups | `C:\ProgramData\OSNotepad` (shared by every Windows user of the PC) |
| The app's secret (`secret_key_base`) | `C:\ProgramData\OSNotepad\secret_key_base`, made by the installer |
| Error log (one per Windows user) | `%LOCALAPPDATA%\OSNotepad\logs\notepad.log` |
| The window's own data: theme, remembered sign-in name, cache (one per Windows user) | `%LOCALAPPDATA%\OSNotepad` (`in.osworks.notepad` in earlier versions; the first start moves it) |
| Working files during an export or import | `%TEMP%\OSNotepad-export-…`, deleted right after it |
| The program | `C:\Program Files\OSNotepad` |

The installer creates the data folder, lets every Windows user of the PC read and write in it, and makes the secret
once (64 random bytes). Every user can read the secret, but only administrators can change it. As on Linux, an
administrator can point the app elsewhere with the `NOTEPAD_DATA_DIR`, `NOTEPAD_SECRET_FILE` and `NOTEPAD_LOG_DIR`
environment variables.

**Backups and CSV export:** drives D: to Z: that are plugged in (USB sticks, SD cards, second disks) are offered with
one click, and the folder field starts in the user's own folder (`C:\Users\<name>`).

To start again from nothing (for a test), uninstall and install again.

## 4. How Windows differs from the Linux package

| | Linux (`.deb`) | Windows (`.exe`) |
|---|---|---|
| Who can open the database file | Only the backend, through the `osnotepad` group (setgid helper `osnotepad-backend`) | Every Windows user of the PC |
| Starting the backend | Through the setgid helper | The window starts the bundled release (`rel\bin\notepad.bat`) directly, with no console window |
| Rights needed to install | `sudo apt install` | Administrator, once |

**Known limit.** Windows has no equivalent of a setgid program that a normal user can run, so the data
folder is shared with every Windows user of the PC. OSNotepad's own sign-in, roles and Activity log still apply inside
the app, but a Windows user who opens `C:\ProgramData\OSNotepad` in File Explorer could copy the database file
itself. The Linux package does not have this limit (NFR-06). To close this gap, a later version could run the
backend as a Windows service under its own account, and give only that account the data folder.

## 5. Status

The Windows build is new in this round. Its Rust code is type-checked for Windows on every change, and the Elixir
code paths for Windows (drive letters, data and log folders) have unit tests. The full installer is proven only by
running the GitHub workflow, or the script on a Windows PC, and then installing it. The acceptance tests in
`docs/acceptance-tests.md` were run on Debian, except DT-25 and DT-27 to DT-29, which were run on Windows 11.
