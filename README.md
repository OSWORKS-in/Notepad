<div align="center">

<img src="src-tauri/icons/128x128.png" alt="OSNotepad logo" width="88" height="88" />

# OSNotepad

**A local multi-user notepad for the desktop: private, offline and simple.**

Several people share one computer, each with their own sign-in, notes, history and backups. Nothing leaves the machine.

[![Version](https://img.shields.io/badge/version-0.7.0-2a45a8?style=flat-square)](mix.exs)
[![License](https://img.shields.io/badge/license-Apache%202.0-2a45a8?style=flat-square)](LICENSE)
[![Platforms](https://img.shields.io/badge/platforms-Linux%20%C2%B7%20Windows%20%C2%B7%20macOS-2a45a8?style=flat-square)](#installation)
[![Offline](https://img.shields.io/badge/works-offline-2a45a8?style=flat-square)](#features)

[![Elixir](https://img.shields.io/badge/Elixir-1.19-4B275F?style=flat-square&logo=elixir&logoColor=white)](https://elixir-lang.org)
[![SQLite](https://img.shields.io/badge/SQLite-3-003B57?style=flat-square&logo=sqlite&logoColor=white)](https://www.sqlite.org)
[![Tauri](https://img.shields.io/badge/Tauri-2-24C8DB?style=flat-square&logo=tauri&logoColor=white)](https://tauri.app)

[Features](#features) · [Screenshots](#screenshots) · [Installation](#installation) · [Forgot your password?](#forgot-your-password) · [Development](#development) · [Documentation](#documentation)

</div>

---

## Screenshots

![OSNotepad in the light theme](docs/screenshots/notes-light.png)

| Dark theme and Details panel | Activity log |
| :---: | :---: |
| ![Dark theme with the Details side panel](docs/screenshots/notes-dark.png) | ![Activity log in the dark theme](docs/screenshots/activity-dark.png) |

| Account and themes | Narrow window (720px) |
| :---: | :---: |
| ![Profile page: photo, profile information and password](docs/screenshots/account-light.png) | ![Editor in a 720px window](docs/screenshots/note-720px-dark.png) |

---

## Features

### Accounts and security

- First-run Admin setup (`/setup`); there are no default passwords
- Passwords hashed with `bcrypt`; sign-in locks for 5 minutes after 5 failed attempts, counted for each computer login
- Changing your password signs you out everywhere else
- Automatic sign-out after 15 idle minutes; two roles, **Admin** and **User**, enforced in the backend
- Password resets use a **temporary password** (`WORD-1234-WORD`): shown once, good for one sign-in within 7 days, then the user chooses their own. An Admin never types or knows anyone's password
- If no Admin can sign in and OSNotepad is not registered, OSWORKS support restores Admin access on the computer itself; a warning shows while only one Admin can sign in
- Optional **registration** with OSWORKS (**Account → Registration**): the registering Admin gets a **recovery key** by email and can reset their own password with it. Only the email, business name, app version and a random install number are sent; never notes, users or passwords
- **Account** page: photo, name, how your name is shown, a short bio and a password change with a strength meter. No email or phone number is stored
- Recent sign-ins, each with the desktop system it was made on (Windows, Linux or macOS), and a theme switcher (Light, Dark, System)

### Rich-text notes

- Formatting toolbar and a `/` command menu: headings, bold, italic, underline, strikethrough, inline code, quote, code block, colours, alignment, lists, checklists, tables, dividers and images up to 5 MB (at most 100 images and 100 MB per note, and 2 GB for all notes)
- To leave a quote or a code block, press `Enter` on an empty last line: twice after your text. In a code block, `Shift+Enter` adds an empty line without leaving
- The toolbar always stays on one row. On a narrow editor its buttons get smaller, then the less used ones move into a **More** (`⋯`) menu
- Eight bundled, OFL-licensed fonts: Noto Sans, Noto Serif, Noto Sans Mono, Lato, Quicksand, Carlito, Caladea and Liberation Serif
- Saves automatically about 1.2 s after you stop typing (`Ctrl+S` saves at once), retries when offline, and resolves edit conflicts. A note without a title is saved as *Untitled note*
- Closing the window saves the open note first. If it cannot be saved, OSNotepad asks before it closes
- Search (`Ctrl+K` or `/`) in any language, pages of results, personal **Pin** and **Star** marks, and **Newest first** or **Pinned first** order
- **Your own order:** drag a note up or down in the list and the others make room for it, or press `Alt+↑` / `Alt+↓` on it. The list then opens in **My order**; every Admin and User keeps their own, and new notes go on top
- **Duplicate by dragging:** open a new note and drag any note from the list onto the empty page. The copy is a note of its own, marked *Duplicate of "…"* at the top; the original stays as it was

### Details panel and history (`Ctrl+.`)

- **Outline:** jump to any heading
- **Info:** words, characters, paragraphs, reading time, who created the note and who edited it last
- **History:** a snapshot for every editing session, line-by-line differences and one-click restore

### Activity log (`/admin/activity`)

- An append-only record, written in the same transaction as every change, that no one can edit or delete
- Shows who did what, when, on which desktop system (Windows, Linux or macOS) and to which note, one row per editing session; filter by user, action and date

### Backup, restore and export

- Portable `.npbak` backups with SHA-256 checksums that move between SQLite and PostgreSQL
- Automatic daily backups (the newest 7 are kept) and backup to a USB drive, while everyone keeps working
- **Backup password:** a backup you save can have a password, which encrypts the whole file (AES-256). **If the password is forgotten, nobody can open that backup.** Saving without one is possible too, after a warning. The daily backups stay in OSNotepad's own data folder and have no password
- Backups from every earlier version can be restored. A backup with a password needs OSNotepad 0.7.0 or later
- Three-step verified restore: type `RESTORE` to confirm, and a backup is made automatically first. A registered computer stays registered when the Admin who registered it is in the backup; otherwise OSNotepad asks to register again
- Export to PDF, Word (.docx), Excel (.xlsx) or UTF-8 CSV: the open note on its own, or every note you can see
  - With a note open, **Export** saves that note as one file named after it, such as `12 - Rent receipt.pdf`; never a `.zip`
  - With no note open, **Export** saves every note you can see as one `.zip` holding a file per note, in the chosen format
  - One note always gives a plain file; several notes always give a `.zip`
  - PDF and Word keep the note's formatting: headings, alignment, lists, task lists, tables, quotes, code and pictures, with Tamil and Hindi text and ₹ amounts shown correctly

### Desktop app

- One bar at the top for everything: the pages (Users, Activity and Backup for Admins only), the buttons of the open page, and a menu under your name with **Account** and **Sign out**
- Opens maximized above the panel or taskbar, and zooms out a step on smaller screens (90% around 1536×864, 80% at 1366×768), so a 14-inch laptop shows the whole app
- No animations: screens, menus and dialogs appear at once; only the loading spinners and the loading bar move, and notes slide aside while you drag one (not with *reduce motion* on)
- Fully offline, with bundled fonts. Only this computer can reach the app (other browsers get `403`), and the database is readable only through the app's own group (`osnotepad`)
- **Terms of Service** and **Privacy Policy** (`/terms`, `/privacy`) explain what is stored, who can see it, how long it is kept and how to reach the Grievance Officer

---

## Installation

**[Download the latest release](https://github.com/OSWORKS-in/Notepad/releases/latest)** and choose the file for your computer:

| Computer | File |
| --- | --- |
| Debian 12/13, Ubuntu (64-bit PC) | `OSNotepad_<version>_amd64.deb` |
| Windows 10/11 (64-bit) | `OSNotepad_<version>_x64-setup.exe` |
| Mac with Apple Silicon (M1 or later) | `OSNotepad_<version>_aarch64.pkg` |
| Mac with an Intel chip | `OSNotepad_<version>_x64.pkg` |

Each file has a `.sha256` file next to it for checking the download, for example `sha256sum -c OSNotepad_0.7.0_amd64.deb.sha256`.

### Linux (`.deb`)

Built for aBCOS (Debian 13, Xfce) and tested on Debian 12.

**Install.** Open a terminal and run this command. It downloads the latest release, checks the download, installs it and deletes
the downloaded file:

```sh
wget -qO- https://github.com/OSWORKS-in/Notepad/releases/latest/download/install.sh | bash
```

If nothing appears, the computer could not reach GitHub: check the internet connection and run it again.

With a `.deb` that is already on the computer, for example one you built, run the same script from this folder:

```sh
bash scripts/install.sh dist/OSNotepad_0.7.0_amd64.deb
```

Or use apt yourself. The first line puts the file where apt can read it; give apt the full path, because a bare file name is
read as a package name:

```sh
install -m 644 ~/Downloads/OSNotepad_0.7.0_amd64.deb /tmp/
sudo apt install /tmp/OSNotepad_0.7.0_amd64.deb
```

**Open.** Use **OSNotepad** in the applications menu (Office), or a terminal:

```sh
osnotepad
```

**Update.** Close OSNotepad, then install the newer version the same way, with the same command. Notes, users, history and
backups are kept. The script also installs a rebuild with the same version number (with apt, add `--reinstall`), and refuses an
older version than the one installed. To see the installed version:

```sh
dpkg -s osnotepad | grep '^Version'
```

**From 0.5.0 or earlier.** Earlier versions were installed as the package `osworks-notepad` (0.4.0 and 0.5.0) or
`notepad-poc` (0.3.0 and before). Close OSNotepad on every account of the computer, then install the new `.deb` as above: it
replaces the old package, whose terminal command goes with it, and moves the notes, users, history, backups and secret to `/var/lib/osnotepad` and `/etc/osnotepad`. If OSNotepad is still open, the install
stops with "OSNotepad is open" before touching any notes; close it and run the same command again. Afterwards, clear what the old package left behind (its empty settings and
its old group); your notes are not touched:

```sh
sudo apt purge osworks-notepad   # or notepad-poc, from 0.3.0 or earlier
```

**Uninstall.** This also deletes the data: every user's notes and account, the activity log, the error log, the daily
backups, the secret, and OSNotepad's folder in each user's home. **It cannot be undone**, so first save a backup somewhere
else, such as a USB drive (Backup page), if you want to keep anything:

```sh
sudo apt remove osnotepad
```

- Updating or reinstalling with a `.deb` never deletes the data.
- Going back to 0.5.0 or earlier does: apt removes `osnotepad` first. Save a backup, install the old version, then restore it.
- If OSNotepad is registered (Account → Registration), unregister first: uninstalling does not remove the registration from the
  OSWORKS service.
- If OSNotepad is open, for any user of the computer, uninstalling closes it.
- Backups and exports you saved yourself, on a USB drive or in Documents for example, are not deleted.
- A home folder that cannot be reached at that moment (locked by encryption, or on a network) keeps its small OSNotepad
  folder. It holds the theme, the remembered sign-in name and a cache, no notes.

**The folders OSNotepad makes:**

| Folder | What is in it |
|---|---|
| `/var/lib/osnotepad` | The notes database with its pictures and users, the daily backups, and the error log (`logs/notepad.log`) |
| `/etc/osnotepad` | The secret made for this computer |
| `~/.local/share/OSNotepad` | The window's own data for each user: theme, remembered sign-in name, cache. No notes. Earlier versions called it `in.osworks.notepad`; the first start moves it |
| `/tmp/OSNotepad-export-…` | Working files during an export or import, deleted right after it |

**Build it yourself** (needs Docker):

```sh
scripts/build-deb.sh            # → dist/OSNotepad_0.7.0_amd64.deb
```

### Windows (`.exe`)

**Install.** Run `OSNotepad_0.7.0_x64-setup.exe` from the release. The installer is not yet code-signed, so Windows may show "Windows protected your PC": choose **More info → Run anyway**.

**Build it yourself.** The installer, `OSNotepad_0.7.0_x64-setup.exe`, is built in either of two ways:

- **On GitHub, no Windows PC needed:** Actions tab → **Windows build** → **Run workflow**, then download the `notepad-windows` artifact.
- **On a Windows PC** with Erlang/OTP 27, Elixir 1.19, Rust (MSVC), the Tauri CLI v2 and Visual Studio Build Tools (C++):

  ```powershell
  powershell -ExecutionPolicy Bypass -File scripts\build-windows.ps1   # → dist\OSNotepad_0.7.0_x64-setup.exe
  ```

Notes are kept in `C:\ProgramData\OSNotepad`, one folder for the PC that only OSNotepad and administrators can open. Uninstalling closes OSNotepad and deletes them, and OSNotepad's folder of every Windows user; updating asks before it closes OSNotepad, and keeps them. See [docs/windows-build.md](docs/windows-build.md).

### macOS (`.pkg`)

**Install.** Open the `.pkg` from the release: `…_aarch64.pkg` for Apple Silicon, `…_x64.pkg` for Intel.

**Build it yourself.** The installer, `OSNotepad_0.7.0_aarch64.pkg` (Apple Silicon) or `…_x64.pkg` (Intel), is built in either of two ways:

- **On GitHub, no Mac needed:** Actions tab → **macOS build** → **Run workflow** (choose `apple-silicon` or `intel`), then download the `notepad-macos-…` artifact.
- **On a Mac** with the Xcode Command Line Tools, Erlang/OTP 27, Elixir 1.19, Rust and the Tauri CLI v2:

  ```sh
  scripts/build-macos.sh   # → dist/OSNotepad_0.7.0_aarch64.pkg
  ```

The package is not yet signed with an Apple Developer ID, so macOS asks once to allow it (System Settings → Privacy & Security → Open Anyway). Notes are kept in `/Library/Application Support/OSNotepad`, one folder for the Mac that only OSNotepad and administrators can open. **To uninstall it,** run `sudo osnotepad uninstall` in Terminal: it asks first, then deletes the app and all of its data. Dragging the app to the Bin leaves the data. See [docs/macos-build.md](docs/macos-build.md).

## Forgot your password?

Click **Forgot password?** on the sign-in page for these steps:

- **A User:** ask your Admin. They click **Password** next to your name under **Users** and give you a temporary password. Sign in with it once, then choose your own.
- **The Admin who registered OSNotepad:** click **Use recovery key**, type the key from the email OSWORKS sent when you registered, and choose a new password. A new key is emailed at once and the old one stops working. After 5 wrong keys, recovery waits 15 minutes. The key email never came, or is lost? While you can still sign in, open **Account → Registration** and click **Send a new recovery key**; look in Junk or Spam too.
- **Another Admin:** ask another Admin to reset your password. If no Admin can sign in and there is no key, contact OSWORKS support at office@osworks.in. An OSWORKS technician restores access on the computer itself, and the step is written to the Activity log.

Keep a second Admin, or register, so you never need OSWORKS support for this. The Users page warns while only one Admin can sign in, and a banner invites Admins to register (it can be hidden for 30 days).

Registration needs the internet; nothing else in OSNotepad does. If the key email cannot be sent, for example offline, OSNotepad shows the key once and emails it by itself as soon as it can: it tries again every 5 minutes while OSNotepad is open, and when it starts, with no one needing to sign in. An email that takes longer than 10 seconds is not started again: OSNotepad shows the key once, and the email still arrives. See [docs/registration-api.md](docs/registration-api.md).

---

## Development

```sh
# Settings and secrets go in .env, which git never stores: copy the example and
# fill it in (it explains each one)
cp .env.example .env

# Put Elixir 1.19 and OTP 27 on the PATH, then fetch and set up everything
. scripts/env.sh
mix setup

# Run the desktop app (Tauri + Phoenix), or the web app alone
cargo tauri dev --no-watch
mix phx.server

# Tests: SQLite, PostgreSQL (TEST_DATABASE_URL in .env) and Rust
mix test
NOTEPAD_DB=postgres mix test
(cd src-tauri && cargo test --workspace)

# Before every commit: format, compile with warnings as errors, and test
mix precommit
```

---

## Documentation

- [Proposal](docs/proposal.md) · [Findings report](docs/findings-report.md) · [Acceptance tests](docs/acceptance-tests.md)
- [Windows build](docs/windows-build.md) · [macOS build](docs/macos-build.md) · [Making a release](docs/releasing.md)
- [Registration service API](docs/registration-api.md)
- [Third-party licences](docs/third-party-licenses.md)

## License

OSNotepad is licensed under the [Apache License 2.0](LICENSE). The Windows installer also includes Microsoft's Visual C++ runtime, which is under Microsoft's own terms.

---

<div align="center">

<a href="https://osworks.in"><img src="docs/images/osworks-mark.svg" alt="OSWORKS" width="76" height="76" /></a>

**OSNotepad** is an open source project by **[osworks.in](https://osworks.in)**.

[osworks.in](https://osworks.in)

</div>
