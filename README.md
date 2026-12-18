<div align="center">

<img src="src-tauri/icons/128x128.png" alt="Notepad logo" width="88" height="88" />

# Notepad

**A local multi-user notepad for the desktop: private, offline and simple.**

Several people share one computer, each with their own sign-in, notes, history and backups. Nothing leaves the machine.

[![Version](https://img.shields.io/badge/version-0.2.0-2a45a8?style=flat-square)](mix.exs)
[![License](https://img.shields.io/badge/license-Apache%202.0-2a45a8?style=flat-square)](LICENSE)
[![Platforms](https://img.shields.io/badge/platforms-Linux%20%C2%B7%20Windows%20%C2%B7%20macOS-2a45a8?style=flat-square)](#installation)
[![Offline](https://img.shields.io/badge/works-offline-2a45a8?style=flat-square)](#features)

[![Elixir](https://img.shields.io/badge/Elixir-1.19-4B275F?style=flat-square&logo=elixir&logoColor=white)](https://elixir-lang.org)
[![Erlang/OTP](https://img.shields.io/badge/Erlang%2FOTP-27-A90533?style=flat-square&logo=erlang&logoColor=white)](https://www.erlang.org)
[![Phoenix](https://img.shields.io/badge/Phoenix-1.8-FD4F00?style=flat-square&logo=phoenixframework&logoColor=white)](https://www.phoenixframework.org)
[![LiveView](https://img.shields.io/badge/LiveView-1.2-FD4F00?style=flat-square&logo=phoenixframework&logoColor=white)](https://github.com/phoenixframework/phoenix_live_view)
[![SQLite](https://img.shields.io/badge/SQLite-3-003B57?style=flat-square&logo=sqlite&logoColor=white)](https://www.sqlite.org)
[![PostgreSQL](https://img.shields.io/badge/PostgreSQL-optional-4169E1?style=flat-square&logo=postgresql&logoColor=white)](https://www.postgresql.org)
[![Tauri](https://img.shields.io/badge/Tauri-2-24C8DB?style=flat-square&logo=tauri&logoColor=white)](https://tauri.app)
[![Rust](https://img.shields.io/badge/Rust-stable-000000?style=flat-square&logo=rust&logoColor=white)](https://www.rust-lang.org)
[![Tailwind CSS](https://img.shields.io/badge/Tailwind%20CSS-4-06B6D4?style=flat-square&logo=tailwindcss&logoColor=white)](https://tailwindcss.com)

[Features](#features) · [Screenshots](#screenshots) · [Tech stack](#tech-stack) · [Installation](#installation) · [Development](#development) · [Documentation](#documentation)

</div>

---

## Screenshots

![Notepad in the light theme](docs/screenshots/notes-light.png)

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
- Passwords hashed with `bcrypt`; sign-in locks for 5 minutes after 5 failed attempts
- Automatic sign-out after 15 idle minutes; two roles, **Admin** and **User**, enforced in the backend
- **Account** page: photo, name, how your name is shown, a short bio and a password change with a strength meter. No email or phone number is stored
- Recent sign-ins and a theme switcher (Light, Dark, System)

### Rich-text notes

- Formatting toolbar and a `/` command menu: headings, bold, italic, underline, strikethrough, inline code, quote, code block, colours, alignment, lists, checklists, tables, dividers and images up to 5 MB
- The toolbar always stays on one row. On a narrow editor its buttons get smaller, then the less used ones move into a **More** (`⋯`) menu
- Eight bundled, OFL-licensed fonts: Noto Sans, Noto Serif, Noto Sans Mono, Lato, Quicksand, Carlito, Caladea and Liberation Serif
- Saves automatically about 1.2 s after you stop typing (`Ctrl+S` saves at once), retries when offline, and resolves edit conflicts
- Search (`Ctrl+K` or `/`), pages of results, personal **Pin** and **Star** marks, and **Newest first** or **Pinned first** order

### Details panel and history (`Ctrl+.`)

- **Outline:** jump to any heading
- **Info:** words, characters, paragraphs, reading time, who created the note and who edited it last
- **History:** a snapshot for every editing session, line-by-line differences and one-click restore

### Activity log (`/admin/activity`)

- An append-only record, written in the same transaction as every change, that no one can edit or delete
- Filter by user, action and date; edits are grouped by session with `old → new` differences

### Backup, restore and export

- Portable `.npbak` backups with SHA-256 checksums that move between SQLite and PostgreSQL
- Automatic daily backups (the newest 7 are kept) and one-click backup to a USB drive
- Three-step verified restore: type `RESTORE` to confirm, and a backup is made automatically first
- UTF-8 CSV export of the notes you can see

### Desktop app

- Opens maximized above the panel or taskbar, and zooms out a step on smaller screens (90% around 1536×864, 80% at 1366×768), so a 14-inch laptop shows the whole app
- No animations: screens, menus and dialogs appear at once; only the loading spinners turn
- Fully offline, with bundled fonts. Only this computer can reach the app (other browsers get `403`), and the database is readable only by its own service account (`notepad-poc-backend`)
- **Terms of Service** and **Privacy Policy** (`/terms`, `/privacy`) explain what is stored, who can see it, how long it is kept and how to reach the Grievance Officer

---

## Tech stack

| Layer | Technology |
| --- | --- |
| Language and runtime | Elixir 1.19 on Erlang/OTP 27 |
| Web framework and UI | Phoenix 1.8, Phoenix LiveView 1.2, Tailwind CSS 4 |
| Editor | Custom rich-text editor (`contenteditable`) with a LiveView hook |
| Database | SQLite (default) or PostgreSQL, through Ecto |
| Desktop shell | Tauri 2 (Rust) with ElixirKit, which starts and stops the Elixir release |
| Packaging | `.deb` (Debian 12/13), `.exe` installer (Windows 10/11), `.pkg` (macOS) |

---

## Installation

### Linux (`.deb`)

Built for aBCOS (Debian 13, Xfce) and tested on Debian 12.

```sh
# Build dist/notepad-poc_0.2.0_amd64.deb (needs Docker)
scripts/build-deb.sh

# Install, remove or purge
sudo apt install ./dist/notepad-poc_0.2.0_amd64.deb
sudo apt remove notepad-poc     # keeps notes, users and backups
sudo apt purge notepad-poc      # deletes all app data and secrets
```

### Windows (`.exe`)

A Windows 10/11 (x64) installer, `OSWORKS Notepad_0.2.0_x64-setup.exe`, is built in either of two ways:

- **On GitHub, no Windows PC needed:** Actions tab → **Windows build** → **Run workflow**, then download the `notepad-windows` artifact.
- **On a Windows PC** with Erlang/OTP 27, Elixir 1.19, Rust (MSVC), the Tauri CLI v2 and Visual Studio Build Tools (C++):

  ```powershell
  powershell -ExecutionPolicy Bypass -File scripts\build-windows.ps1   # → dist\OSWORKS Notepad_0.2.0_x64-setup.exe
  ```

Notes are kept in `C:\ProgramData\OSWORKS Notepad`, shared by every Windows user of the PC. See [docs/windows-build.md](docs/windows-build.md).

### macOS (`.pkg`)

A macOS installer, `OSWORKS Notepad_0.2.0_aarch64.pkg` (Apple Silicon) or `…_x64.pkg` (Intel), is built in either of two ways:

- **On GitHub, no Mac needed:** Actions tab → **macOS build** → **Run workflow** (choose `apple-silicon` or `intel`), then download the `notepad-macos-…` artifact.
- **On a Mac** with the Xcode Command Line Tools, Erlang/OTP 27, Elixir 1.19, Rust and the Tauri CLI v2:

  ```sh
  scripts/build-macos.sh   # → dist/OSWORKS Notepad_0.2.0_aarch64.pkg
  ```

The package is not yet signed with an Apple Developer ID, so macOS asks once to allow it (System Settings → Privacy & Security → Open Anyway). Notes are kept in `/Library/Application Support/OSWORKS Notepad`, shared by every user of the Mac. See [docs/macos-build.md](docs/macos-build.md).

---

## Development

```sh
# Put Elixir 1.19 and OTP 27 on the PATH, then fetch and set up everything
. scripts/env.sh
mix setup

# Run the desktop app (Tauri + Phoenix), or the web app alone
cargo tauri dev --no-watch
mix phx.server

# Tests: SQLite, PostgreSQL and Rust
mix test
NOTEPAD_DB=postgres mix test
(cd src-tauri && cargo test --workspace)

# Before every commit: format, compile with warnings as errors, and test
mix precommit
```

---

## Documentation

- [Proposal](docs/proposal.md) · [Findings report](docs/findings-report.md) · [Acceptance tests](docs/acceptance-tests.md)
- [Windows build](docs/windows-build.md) · [macOS build](docs/macos-build.md)
- [Third-party licences](docs/third-party-licenses.md)

## License

Notepad is licensed under the [Apache License 2.0](LICENSE).

---

<div align="center">

<a href="https://osworks.in"><img src="docs/images/osworks-mark.svg" alt="OSWORKS" width="76" height="76" /></a>

**Notepad** is an open source project under **[OSWORKS](https://osworks.in)**.

[osworks.in](https://osworks.in)

</div>
