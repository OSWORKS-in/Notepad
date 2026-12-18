<div align="center">

<img src="src-tauri/icons/128x128.png" alt="Notepad logo" width="72" height="72" />

# Notepad

Offline, multi-user desktop and web notepad built with **Elixir**, **Phoenix LiveView**, **SQLite / PostgreSQL**, and **Tauri v2 + ElixirKit**.

</div>

---

## Screenshots

![Notepad light theme](docs/screenshots/notes-light.png)

| Dark theme & side panel | Activity log |
| :---: | :---: |
| ![Dark theme with Details side panel](docs/screenshots/notes-dark.png) | ![Activity log in dark theme](docs/screenshots/activity-dark.png) |

| Account & themes | Responsive (`720px`) |
| :---: | :---: |
| ![Profile page in three columns: photo, profile information and password](docs/screenshots/account-light.png) | ![Responsive 720px editor view](docs/screenshots/note-720px-dark.png) |

---

## Features

- **Multi-user accounts & security**
  - First-run Admin setup (`/setup`) with no default passwords
  - `bcrypt` password hashing and 5-attempt / 5-minute login lockout
  - 15-minute idle auto sign-out and role-based access control (`Admin` vs `User`)
  - Account page (`/account`) opening on a **Profile** tab that uses the full window width: photo, first and last name, how your name is shown and a short bio, with the password change (strength meter) beside them. No email or phone number is stored
  - Recent sign-ins and a theme switcher (Light / Dark / System) on their own tabs
- **Rich-text editor & notes**
  - Formatting toolbar and `/` slash command menu (headings, bold, italic, underline, strike, inline code, quote, code block, 8 bundled fonts, colours, alignment, lists, checklists, tables, dividers, and images up to 5 MB)
  - The toolbar always stays on one row: on a narrow editor its buttons get smaller, then the less used ones move into a **More** (`⋯`) menu at its end
  - Eight fonts, all bundled and OFL-licensed: Noto Sans, Noto Serif, Noto Sans Mono, Lato, Quicksand, Carlito, Caladea and Liberation Serif
  - Automatic saving (~1.2 s after typing stops, `Ctrl+S` to save immediately) with offline/retry handling and edit-conflict resolution
  - Case-insensitive search (`Ctrl+K` / `/`), pagination, personal Pin & Star marks, and `Newest first` / `Pinned first` sorting
- **Side panel & version history (`Ctrl+.`)**
  - **Outline:** Clickable heading navigation
  - **Info:** Word, character, and paragraph counts, read time, creator, and last editor
  - **History:** Edit-session snapshots with line-level diffs and one-click version restore
- **Activity log (`/admin/activity`)**
  - Immutable, append-only audit log written atomically with every change
  - Filters by user, action, and date range with grouped `old → new` edit-session diffs
- **Backup, restore & export**
  - Portable, SHA-256 checksummed `.npbak` backups (works across SQLite and PostgreSQL)
  - Automatic daily backups (newest 7 kept) and one-click USB drive detection with native folder/file picker
  - 3-step verified restore (`RESTORE` confirmation + automatic pre-restore backup)
  - UTF-8 CSV export for visible notes
- **Terms of Service & Privacy Policy** (`/terms`, `/privacy`)
  - Written for Notepad by OSWORKS: what is stored on this computer, who can see it, retention, your rights and the Grievance Officer contact
  - A plain page with the Notepad logo at the top left and a footer linking the other page; reached from the sign-in page and **Account → About**, which also shows the app version
- **Desktop & offline first**
  - Opens maximized over the desktop's free area (above the panel or taskbar) and zooms out a step on smaller screens (90% around 1536×864, 80% at 1366×768), so a 14-inch laptop shows the whole app
  - No animations: screens, menus and dialogs appear at once; only the loading spinners turn
  - Runs completely offline with bundled fonts, local-only access guard (`403` for external browsers), and privilege-separated SQLite storage (`notepad-poc-backend`)

---

## Development

```sh
# Source Elixir 1.19 + OTP 27 PATH
. scripts/env.sh
mix setup

# Run desktop app (Tauri + Phoenix) or web app alone
cargo tauri dev --no-watch
mix phx.server

# Run tests (SQLite / PostgreSQL / Rust)
mix test
NOTEPAD_DB=postgres mix test
(cd src-tauri && cargo test --workspace)
```

---

## Build & Install (`.deb`)

```sh
# Build Debian 12/13 package into dist/notepad-poc_0.2.0_amd64.deb (requires Docker)
scripts/build-deb.sh

# Install / remove / purge
sudo apt install ./dist/notepad-poc_0.2.0_amd64.deb
sudo apt remove notepad-poc     # keeps notes, users & backups
sudo apt purge notepad-poc      # deletes all app data & secrets
```

---

## Build & Install (Windows `.exe`)

A Windows 10/11 (x64) installer, `OSWORKS Notepad_0.2.0_x64-setup.exe`, is built in either of two ways:

- **On GitHub, no Windows PC needed:** Actions tab → **Windows build** → **Run workflow**, then download the `notepad-windows` artifact from the finished run.
- **On a Windows PC** with Erlang/OTP 27, Elixir 1.19, Rust (MSVC), the Tauri CLI v2 and Visual Studio Build Tools (C++):

  ```powershell
  powershell -ExecutionPolicy Bypass -File scripts\build-windows.ps1   # → dist\OSWORKS Notepad_0.2.0_x64-setup.exe
  ```

Notes are kept in `C:\ProgramData\OSWORKS Notepad`, shared by every Windows user of the PC. Full steps and the Windows limits: [docs/windows-build.md](docs/windows-build.md).

---

## Build & Install (macOS `.pkg`)

A macOS installer, `OSWORKS Notepad_0.2.0_aarch64.pkg` (Apple Silicon) or `…_x64.pkg` (Intel), is built in either of two ways:

- **On GitHub, no Mac needed:** Actions tab → **macOS build** → **Run workflow** (choose `apple-silicon` or `intel`), then download the `notepad-macos-…` artifact from the finished run.
- **On a Mac** with the Xcode Command Line Tools, Erlang/OTP 27, Elixir 1.19, Rust and the Tauri CLI v2:

  ```sh
  scripts/build-macos.sh   # → dist/OSWORKS Notepad_0.2.0_aarch64.pkg
  ```

The package is not yet signed with an Apple Developer ID, so macOS asks once to allow it (System Settings → Privacy & Security → Open Anyway). Notes are kept in `/Library/Application Support/OSWORKS Notepad`, shared by every user of the Mac. Full steps and the macOS limits: [docs/macos-build.md](docs/macos-build.md).

---

## Documentation & Licence

- [Proposal](docs/proposal.md) · [Findings Report](docs/findings-report.md) · [Acceptance Tests](docs/acceptance-tests.md) · [Windows build](docs/windows-build.md) · [macOS build](docs/macos-build.md)
- Licensed under the **Apache License 2.0** — see [LICENSE](LICENSE).
- Third-party packages and their licences: [docs/third-party-licenses.md](docs/third-party-licenses.md).
