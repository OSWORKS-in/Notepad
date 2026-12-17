# notepad-poc

A small multi-user notepad for aBCOS (Debian 13, Xfce). It is a proof of concept for
TransAcct Desktop: Elixir, Phoenix LiveView and SQLite, run as a desktop app by
[Tauri](https://tauri.app) and [ElixirKit](https://github.com/livebook-dev/elixirkit),
and installed from a single `.deb`.

- Requirements: the client's SRS, *Notepad Proof of Concept* (14 Dec 2026).
- Our approach and open questions: [docs/proposal.md](docs/proposal.md).
- Licences of every package used: [docs/third-party-licenses.md](docs/third-party-licenses.md).

## What it does

- **Accounts.** The first Admin is created on first launch. There are no default users.
  Passwords are stored with bcrypt. Five wrong passwords lock a username for 5 minutes.
  Users are signed out after 15 minutes idle.
- **Notes.** Each note has a title, formatted text and an optional rupee amount, stored
  as whole paise. The list pages, searches, and shows both the page total and the total of all
  matching notes. Users see only their own notes; Admins see all of them. Every rule is
  checked on the server.
- **Activity log.** Every change is written in the same transaction as the log entry. The
  app has no way to edit or delete log entries.
- **Backup.** Admins can back up to any folder or USB drive, and restore. A restore checks
  the file, warns, and saves a copy of the current data first. One automatic backup a day
  is made and the newest 7 are kept.
- **CSV export.** Any user can export the notes they can see.
- **Version history.** Every edit session is kept as a version (who, when, what changed).
  Anyone who can edit the note can preview an earlier version and restore it.
- **Terms and Privacy.** `/terms` and `/privacy` can be read signed in or out. They are a
  draft written for this PoC and need the client's legal review before release.

## The interface

The look follows the OSWORKS Model 2 design system: 13px Inter text, 32px controls,
thin lines, one accent colour (ink blue), and colour only where it means something.
It has light and dark themes from the same tokens.

![Notes, light theme: the sidebar, a search with two matches and the open note](docs/screenshots/notes-light.png)

| Dark theme | Activity log | 720px wide |
| --- | --- | --- |
| ![Notes in the dark theme](docs/screenshots/notes-dark.png) | ![Activity log with old and new values](docs/screenshots/activity-dark.png) | ![The editor as a panel over the list at 720px](docs/screenshots/note-720px-dark.png) |

- **Shell.** A sidebar holds Notes (with a count), the Admin pages (Users, Activity,
  Backup), and at the bottom the user (opens Account) and Sign out, which asks before
  signing out. Below 1024px wide the sidebar becomes a drawer opened from the top bar.
- **Account.** One page that does not scroll: a profile strip (name, role, member since,
  last sign-in, notes) above four tabs: Password, Sign-ins, Appearance (light, dark or
  system) and About. The tab is in the address (`/account?tab=sign-ins`).
- **Notes.** One screen with three panes: the sidebar, the notes list, and the editor.
  Clicking a note opens it beside the list; the list keeps its search and page. Below
  1100px wide the editor slides over the list as a panel.
- **Editor.** A toolbar with undo/redo, text style (normal, headings, quote, code block),
  font (sans, serif, mono), text colour and highlight, bold/italic/underline/strike,
  alignment, bullet, numbered and check lists, indent, inline code, tables, images
  (PNG/JPEG/GIF/WebP up to 5 MB, stored in the app) and dividers. Typing `/` opens the
  same blocks as a menu. With the caret in a table, a small bar above it adds or removes
  rows and columns or deletes the table; Backspace right after a table (or Delete right
  before one) outlines it, and a second press removes it. Ctrl+Z brings it back. The editor is plain JavaScript in `assets/js/editor/` with no npm
  packages; the server checks every document against a whitelist
  (`Notepad.Notes.Content`) and escapes it when drawing it (`NotepadWeb.NotesLive.Doc`).
- **Autosave.** Changes are saved about 1.2 seconds after typing stops, and at once when
  leaving the note or the window. The bar shows Saving…, Saved, or what went wrong:
  *Offline – will save when back* (connection lost), *Notepad is taking too long to reply*
  or *The database is busy* (retried after 4, 8, then every 15 seconds), or *Not saved –*
  followed by the actual reason (for example the amount, or a note over 2 MB). The full
  message is also in the tooltip. The server repairs small structure slips from the editor
  (empty text, text straight in a table cell, a heading level above 3, an unknown colour)
  instead of refusing the save. A new note is saved once it has a title. If someone else saved the note in
  the meantime, a banner offers their version or yours. Each save writes its activity log
  entry (old and new values) in the same transaction as the note (FR-12). The Activity
  screen shows the saves of one edit session (from opening a note to leaving it, or 2
  minutes idle) as **one row**: first value → last value, the session's times and how many
  saves it took.
- **Side panel.** Closed when you sign in; opened and closed with the panel button or
  Ctrl+. Once opened it stays open from note to note until you close it or sign out (the
  `np_panel` cookie, cleared at every sign-in and sign-out). Tabs: Outline (headings, click to jump), Info (words,
  characters, paragraphs, read time, created and edited by), History (versions, preview,
  restore) and Images. Pin (a pushpin icon) and star are personal. The list is newest first (FR-09); the
  **Newest first / Pinned first** button above it puts your pinned notes on top, then your
  starred ones (`?sort=pinned`). Below 1280px the panel slides over the editor.
- **Sign-in.** Every password box has a show/hide eye. "Remember me" keeps only the
  username (signed cookie, one year); the 15-minute idle sign-out still applies.
- **Keyboard.** Ctrl+K or `/` search, Ctrl+N new note, Ctrl+. side panel, Esc close the
  note. Ctrl+B/I/U and the usual editor keys work in the text.
- **Other pages.** Users, Activity and Backup use the same tables, tags and side panels.
  Confirmations (delete a note, deactivate a user, restore a backup) are centred dialogs.

The styles are plain CSS in `assets/css/theme.css` (colour tokens for both themes) and
`assets/css/osworks-ui.css` (components), plus Tailwind for layout. The chosen theme is
kept in an `np_theme` cookie in the window's own storage, so the page opens in the right
colours with no flash.

The window opens at 1180 × 780, or smaller if the screen's free area is smaller (for
example a 1366 × 768 laptop with a panel), and never below 720 × 520. To save memory the
shell sets `WEBKIT_SKIA_ENABLE_CPU_RENDERING=1` unless it is already set, and uses
WebKit's small document-viewer cache (see the findings report, §3).

## Layout

| Path | What it is |
| --- | --- |
| `lib/notepad/` | Contexts: `Accounts`, `Authz`, `Notes`, `Money`, `Audit`, `Backup`, `Export`, `Desktop` |
| `lib/notepad_web/` | LiveViews, the session controller and `DesktopGuard` |
| `src-tauri/` | The Tauri desktop shell (`src/main.rs`) |
| `src-tauri/helper/` | `notepad-poc-backend`, the setgid helper that starts the Elixir release |
| `packaging/` | The Debian 12 build image, the in-container build script, `postinst` and `postrm` |
| `scripts/` | `env.sh` (toolchain PATH), `build-deb.sh`, `licenses.sh` |

## Development

### Toolchain

- Elixir 1.19 on Erlang/OTP 27. ElixirKit needs Elixir 1.19; Debian 13 ships 1.18.
- Rust (stable) and `cargo install tauri-cli --locked`.
- The WebKitGTK headers: `libwebkit2gtk-4.1-dev libxdo-dev libssl-dev librsvg2-dev`.

`scripts/env.sh` puts the asdf-installed Elixir and Erlang on `PATH` without the asdf
shims. Source it in each shell:

```sh
. scripts/env.sh
mix setup
```

### Run it

```sh
cargo tauri dev --no-watch     # from the repo root: the desktop window, backed by `mix phx.server`
mix phx.server                 # the web app alone, at http://localhost:4000
```

In debug builds the shell runs `mix phx.server` in this folder on a free port. The window
then opens the same launch-token URL as the installed app.

### Tests

The same code runs on SQLite (the default) and PostgreSQL. `NOTEPAD_DB` picks the adapter at
compile time. PostgreSQL builds go to `_build/postgres`, so switching does not force a
full rebuild.

```sh
mix test                                    # SQLite
docker run -d --name notepad-poc-pg -p 127.0.0.1:55432:5432 \
  -e POSTGRES_PASSWORD=postgres postgres:17
NOTEPAD_DB=postgres mix test                # PostgreSQL on port 55432
(cd src-tauri && cargo test --workspace)    # the shell and the helper
mix precommit                               # before committing
```

CI (`.github/workflows/ci.yml`) runs:

- the Elixir tests on both databases;
- `cargo fmt`, `clippy` and `cargo test` for the shell;
- outside pull requests, the `.deb` build, uploaded as an artifact.

## Building the .deb

```sh
scripts/build-deb.sh        # needs Docker; output in dist/notepad-poc_0.2.0_amd64.deb
```

The build runs in a Debian 12 (bookworm) container with Erlang/OTP 27
(`packaging/Dockerfile.build`). Programs built on Debian 12 also run on Debian 13, but
not the other way round, so one package installs and starts on both Debian 12 and
Debian 13 / aBCOS. After building, the script checks that no bundled program needs a
newer C library (glibc 2.36) than Debian 12 has. It builds:

1. the helper;
2. the Elixir release, with its own Erlang runtime;
3. the Tauri app, bundled with both of the above.

The first build downloads Elixir, Rust, tauri-cli, the Hex packages and the tailwind and
esbuild binaries. Docker volumes cache them for later builds. The installed app itself
never uses the network.

## Install and remove

```sh
sudo apt install ./notepad-poc_0.2.0_amd64.deb
```

Then start **Notepad** from the Xfce menu (Office). On first launch it asks you to create
the Admin account.

The package runs on Debian 12 and Debian 13 (amd64). It needs `libwebkit2gtk-4.1-0` and
GTK from the Debian archive. If aBCOS does not include them, an offline install fails
(see the proposal).

| Command | Effect |
| --- | --- |
| `sudo apt remove notepad-poc` | Removes the program. Notes, backups and the secret are kept. |
| `sudo apt purge notepad-poc` | Also deletes `/var/lib/notepad-poc`, `/etc/notepad-poc` and the `notepad` group. |

### Where things are

| Path | Contents | Owner, mode |
| --- | --- | --- |
| `/usr/bin/notepad-poc` | The desktop shell | root, 0755 |
| `/usr/lib/notepad-poc/notepad-poc-backend` | Setgid helper | root:notepad, 2755 |
| `/usr/lib/notepad-poc/rel/` | The Elixir release | root, read-only |
| `/var/lib/notepad-poc/notepad.db` | The database (WAL mode) | group `notepad`; folder 2770 |
| `/var/lib/notepad-poc/backups/auto/` | Daily automatic backups (newest 7) | as above |
| `/var/lib/notepad-poc/backups/pre-restore/` | Copies made before each restore | as above |
| `/etc/notepad-poc/secret_key_base` | Session secret, generated at install | root:notepad, 0640 |
| `~/.local/state/notepad-poc/notepad.log` | Warnings and errors, e.g. why a save failed (no note text; 1 MB × 3 files). `NOTEPAD_LOG_DIR` or `XDG_STATE_HOME` move it. | the user |

If a save fails, the status at the top of the note says why. To report it, send the
last lines of `notepad.log`: each failed save is logged with the note number, the step
that failed and the reason.

## Backup and restore

Open **Admin → Backup**.

- **Back up now.** Choose a folder or a USB drive. The file is named
  `notepad-poc-backup-YYYY-MM-DD_HHMMSS.npbak`.
- **Restore.** Choose a backup file, or one of the automatic backups listed. The app
  checks the file and shows its date and row counts. Type `RESTORE` to confirm. The app
  then saves the current data to `backups/pre-restore/` and replaces it in one
  transaction. Everyone is signed out afterwards.

CSV export is on the Notes page (**Export CSV**). It writes the notes you can see to
`notepad-poc-notes-<date>.csv`.

A backup is a gzip file. It holds a header, every table's rows as JSON lines, and a SHA-256
checksum. It is not a copy of the `.db` file, so a backup restores on SQLite and on
PostgreSQL alike.

## Security design

- **The database is unreadable by OS users (NFR-06).** It lives in a folder that only the
  `notepad` group can open. Users are not in that group. The shell starts the backend
  through `notepad-poc-backend`, which is setgid `notepad`. The helper:
  - clears the environment and passes on only the PubSub address, launch token and port;
  - sets all three group ids, refuses to run as root, and runs the release from a fixed
    root-owned path.

  Because the backend's group differs from the user's, the user cannot attach a debugger
  to it or read its memory.
- **Only the app window gets in (NFR-08).**
  - The backend listens on `127.0.0.1` on a random port.
  - The shell makes a 32-byte random token. The backend sends it back with its "ready"
    message, which proves the shell is talking to its own backend.
  - The window opens `/desktop/auth?t=<token>`. The token works once and gives the window
    a session cookie.
  - Every other request (another browser, `curl`, a reused token, a wrong `Host` header)
    gets 403. The LiveView socket checks the origin and the same session.
- **No default users. Secrets are generated at install (NFR-09).**
- **No telemetry, no network use at run time (NFR-02, NFR-10).**

This keeps out other OS users and web pages. It cannot stop someone who controls the same
OS account from running the helper themselves; for them, the app login is the barrier.
The findings report covers this.

## Licences (NFR-16)

[docs/third-party-licenses.md](docs/third-party-licenses.md) lists every Elixir and Rust
package in the build with its licence. `scripts/licenses.sh` regenerates it from
`mix.lock` and `cargo metadata`. Almost all are MIT, Apache-2.0, BSD or ISC.
The one bundled asset is the Inter typeface (v4.1, SIL Open Font License 1.1); its
licence text ships beside the font files in `priv/static/fonts/Inter-OFL.txt`.

Exceptions:

- **MPL-2.0.** Tauri uses five Rust crates under the Mozilla Public License 2.0:
  `selectors`, `cssparser`, `cssparser-macros`, `dtoa-short` and `option-ext`. They are
  compiled into `/usr/bin/notepad-poc` unchanged. Their source code is on
  [crates.io](https://crates.io) at the versions in `src-tauri/Cargo.lock`, and in each
  crate's repository linked from there.
- **LGPL.** The window uses WebKitGTK and GTK. They are LGPL system libraries installed
  from Debian, not shipped in this package.
