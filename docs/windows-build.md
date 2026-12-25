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
GitHub-hosted Windows Server 2022 machine. It then runs the tests of the background service (section 4) and tests the
installer (`scripts/test-windows-install.ps1`): it installs, updates and uninstalls OSNotepad while it is open. It also adds
a second Windows user, who must not be able to open the data folder, but must be able to use the app, save a backup and
restore it. If a check fails, the run fails and gives no setup file. The test deletes OSNotepad's data, so it refuses to run
on any other PC.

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
   and the background service (`src-tauri/tauri.windows.conf.json`), then the window, then the installer;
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

The first update from a version without the background service (section 4) also closes the data folder to other programs
and makes a new secret. Everyone then signs in once more. If a new recovery key was still waiting to be emailed, an Admin
sends a new one.

**From 0.5.0 or earlier.** Those versions were called "OSWORKS Notepad". The installer removes the old program and moves
its data from `C:\ProgramData\OSWORKS Notepad` to `C:\ProgramData\OSNotepad`. If the data cannot be moved, it says so
and stops, and the notes stay in the old folder.

**To uninstall it:** **Settings → Apps → OSNotepad → Uninstall**. OSNotepad closes by itself if it is open. If it cannot
be closed, the uninstaller says so and offers to try again; until then nothing is deleted. Uninstalling removes the
background service and deletes `C:\ProgramData\OSNotepad`: every user's notes and account, the activity log, the daily
backups and the error logs. The `OSNotepad` folder in the local app data of every Windows user (theme, remembered sign-in
name and cache) goes too. It cannot be undone, so first save a backup somewhere else, such as a USB drive. (Running the setup file again and choosing to uninstall there keeps the data, because Windows
cannot tell it apart from an update.)

## 3. Where the data is

| What | Where |
|---|---|
| Notes database, images, daily backups | `C:\ProgramData\OSNotepad` (one for the PC; only OSNotepad's service, Windows itself and administrators can open it) |
| The app's secret (`secret_key_base`) | `C:\ProgramData\OSNotepad\secret_key_base`, made by the installer |
| Error logs (one for the PC) | `C:\ProgramData\OSNotepad\logs`: `notepad.log` for the app, `service.log` for the background service. An administrator can open them |
| The window's own data: theme, remembered sign-in name, cache (one per Windows user) | `%LOCALAPPDATA%\OSNotepad` (`in.osworks.notepad` in earlier versions; the first start moves it) |
| Working files | `temp` and `handover` in `C:\ProgramData\OSNotepad`, one private folder for each open window, deleted when it closes |
| The program | `C:\Program Files\OSNotepad` |

The installer creates the data folder, closes it to everyone but OSNotepad's service, Windows and administrators, and makes
the secret once (64 random bytes). An update keeps both. If the folder is open to others, for example from an earlier
version, the installer closes it and makes a new secret.

**Backups and CSV export:** drives D: to Z: that are plugged in (USB sticks, SD cards, second disks) are offered with
one click, and the folder field starts in the user's own folder (`C:\Users\<name>`). The window reads and writes these files
with the user's own rights, so a backup can be saved only where that user may save files.

To start again from nothing (for a test), uninstall and install again.

## 4. How Windows differs from the Linux package

| | Linux (`.deb`) | Windows (`.exe`) |
|---|---|---|
| Who can open the database file | Only the backend, through the `osnotepad` group (setgid helper `osnotepad-backend`), and root | Only the backend, through the service's own account, Windows itself and administrators |
| Starting the backend | Through the setgid helper | Through the background service, **OSNotepad** (`osnotepad-service.exe`) |
| The user's own folders | The backend opens them | The window opens them, because the service cannot |
| Rights needed to install | `sudo apt install` | Administrator, once |

**The background service.** It starts with Windows and runs under its own account, `NT SERVICE\OSNotepad`, which has no
administrator rights. When someone opens OSNotepad, the window asks the service for a backend. The service gets that
person's name from Windows, starts one backend for that window, and stops it when the window closes. A person can have up to
8 windows open, and the PC 32. Its code is in `src-tauri/service`.

If OSNotepad says that its service does not answer, restart the PC, or start **OSNotepad** in the Windows **Services** app.
If that does not help, run the setup file again; the notes are kept.

**Limits.** Administrators of the PC can open the data, as root can on Linux. Versions before the service shared the folder
with every Windows user of the PC; copies of the database that someone made then cannot be protected afterwards.

## 5. Status

The checks on GitHub that run with every change use Linux only. They format-check the Windows code and test the Elixir code
paths for Windows (drive letters, data folder, handing files over). The background service is new. Its tests ran in Wine,
which cannot show who may open a folder. That, and the whole installer, is proven only by running the GitHub workflow and
then installing OSNotepad on a real PC. The acceptance tests in `docs/acceptance-tests.md` were run on Debian, except DT-25
and DT-27 to DT-29, which were run on Windows 11.
