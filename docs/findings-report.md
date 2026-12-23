# OSNotepad: Findings Report

> **OSNotepad** by OSWORKS.in was called "Notepad" until version 0.6.1. The SRS uses the earlier name.

**OSWORKS** · Draft, 16 Dec 2026 · For the TransAcct Desktop team

> Draft. The figures come from our acceptance run on a 4 GB, 2-CPU Debian 13 Xfce virtual
> machine that stands in for aBCOS (`docs/acceptance-tests.md`). The client will repeat
> the tests on a real aBCOS PC.

## 1. Answers in brief

| Question from the SRS | Answer | Evidence |
| --- | --- | --- |
| Can a Phoenix LiveView app be installed as one `.deb` and started from the menu? | Yes. Tauri builds the `.deb`, which contains its own Erlang runtime. | `scripts/build-deb.sh`, AT-01, AT-02 |
| Does it run well on a 4 GB PC? | Speed, yes: it starts in 2–5 s and lists or searches 10,000 notes in under 0.7 s. Memory, not quite: about 485 MB against the 400 MB target, most of it the WebKit window. | §3; AT-13 and NFR-05 |
| Are permissions enforced in the backend for several users on one PC? | Yes. Every rule is in one module, `Notepad.Authz`, and every context function calls it. | Tests; AT-03, AT-04 |
| Does the same code run on SQLite and PostgreSQL? | Yes. One code base, one set of migrations, one test suite run on both in CI. | CI; AT-14 |
| Can a non-technical user back up and restore safely? | Yes. One checked file, a typed confirmation, and an automatic copy of the current data before each restore. | AT-11 |

## 2. Desktop shell: Tauri + ElixirKit compared with Elixir Desktop (NFR-12)

We built OSNotepad with **Tauri v2 and ElixirKit**. We assessed Elixir Desktop from its
documentation and source. We did not build the app twice.

| | Tauri + ElixirKit (built) | Elixir Desktop (assessed) |
| --- | --- | --- |
| Window | System WebKitGTK. Its look matches other Xfce apps. | wxWidgets webview through Erlang's `wx`, which needs Erlang built with wx. |
| Packaging | `cargo tauri build` makes the `.deb`, menu entry and icons. We added only `postinst` and `postrm`. | No `.deb` tooling. We would write the packaging ourselves. |
| Native dialogs | `tauri-plugin-dialog`. The folder picker for USB drives was a few lines. | Possible through `wx`, with more code. |
| Shell size | The window program is 6.0 MB and the setgid helper 0.3 MB. The Elixir release, with its own Erlang runtime, takes 33 MB on disk. | Similar release size, plus the wx libraries. |
| Maturity | Tauri is widely used. ElixirKit is v0.1 (Livebook team); we pin a commit. | Older; used in production by a few apps. |
| Windows and macOS | The same shell builds `.msi` and `.dmg` (§6). | Supported, with more work per platform. |

**Recommendation:** use Tauri + ElixirKit for TransAcct Desktop. Vendor ElixirKit, or pin
it to a reviewed commit, until it reaches 1.0. The parts we rely on are under 700 lines
of Rust and Elixir and easy to maintain ourselves.

## 3. Measurements

| What | Target | Result |
| --- | --- | --- |
| `.deb` size | — | 15.2 MiB (15,914,940 bytes) |
| Installed size | — | 36.5 MB (`Installed-Size` 36,528 KB) |
| Start, launch to sign-in screen | < 10 s (NFR-05) | 2.7–4.6 s after a reboot; 1.9–2.7 s when started again |
| Memory, shell + backend + webview, 10,000 notes | < 400 MB (NFR-05) | **About 485 MB: not met.** See below. |
| Open the list, 10,000 notes, first page | < 2 s (NFR-05, AT-13) | 0.38–0.41 s on the test PC, from click to screen (7–36 ms of it in the database) |
| Search across 10,000 notes | — | 0.64–0.67 s from the last key press, of which 300 ms is the search field waiting for more typing |
| Backup and restore, 10,731 notes | — | Backup to USB 1.5 s (1.1 MB file); restore 2.3 s |
| Integrity after `kill -9` and power-off during saves | `PRAGMA integrity_check` = ok | ok both times; the last committed note was present (AT-10) |

The times on the test PC were taken on screen, from the click or key press until the list
stopped changing, three runs each. The database times come from `Notepad.LoadTest`, which
times list, paging and search through the same function the screen uses.

**Memory.** We measured proportional memory (PSS, so shared libraries are not counted
twice) with Admin signed in and 10,733 notes listed. The total is about 485 MB:

| Process | MB |
| --- | --- |
| WebKit web process (draws the page) | 247 |
| Erlang backend | 107 |
| Tauri shell | 92 |
| WebKit network process | 36 |

Two settings helped and are now built in: WebKit draws with the CPU
(`WEBKIT_SKIA_ENABLE_CPU_RENDERING=1`, unless the user sets it) and uses its small
"document viewer" cache. Together they saved about 24 MB (509 → 485 MB). Turning off
WebKit's compositing, and Erlang's smaller memory allocator settings, did not help. The
backend's share is already small. Most of the rest is WebKitGTK itself, so the 400 MB
target cannot be reached with a WebKit window, whichever shell is used. We suggest a
target of 500 MB for TransAcct Desktop on 4 GB PCs, or treating 400 MB as the
backend-and-data budget.

## 4. Problems met and how we solved them

1. **ElixirKit's channel accepts the first program that connects.** The shell opens a
   local port and starts the backend, which connects back. Another local program could
   connect first and point the window at its own server. *Fix:* the shell makes a random
   32-byte token and gives it only to the backend. It opens the window only if the
   backend's "ready" message returns the token (compared in constant time). We will report
   this upstream.
2. **ElixirKit needs Elixir 1.19; Debian 13 ships 1.18 (Debian 12, 1.14).** The build container downloads
   Elixir 1.19.5 and checks its checksum. Nothing extra is installed on the PC, because
   the release carries its own runtime.
3. **Debian's `/bin/sh` drops the `osnotepad` group.** The Elixir release starts through a
   shell script. On Debian, `dash` resets an effective group that differs from the real
   group, so the helper's setgid had no effect. *Fix:* the helper sets all three group ids
   before it starts the release.
4. **LiveView's socket bypasses the router's plugs.** The check that only the app window
   may connect therefore had to be made twice: once for pages (a plug) and once for the
   socket (origin check plus a session check on mount).
5. **The first install refused its own window.** The window first shows a splash page
   served by Tauri itself and then moves to the backend's address, so the browser engine
   treats the sign-in redirect as coming from another site. A session cookie marked
   `SameSite=Strict` is held back in that case, so the app's own window got "Forbidden".
   Tests did not catch this because the guard is off in development. *Fix:* the cookie is
   now `SameSite=Lax`, and a test pins it. Only the app's own window has this cookie, so
   the change loses nothing. Lesson for TransAcct: run the packaged build on the target
   PC early, not only `mix test` and the dev shell.
6. **SQLite made the database readable, not writable, by the other OS users.** The helper
   sets umask 007 so that every file is shared with the `osnotepad` group. SQLite ignores
   this for new databases: it uses mode 0644, which the umask turns into 0640, and its
   `-wal` and `-shm` files copy that mode. The first OS user to start the app would own
   a database that the next user could only read. *Fix:* before SQLite opens the
   database, the app creates the file itself with mode 0660 and repairs the mode of files
   it owns. The package's install script also repairs existing files. This matters for
   TransAcct as well: SQLite on a shared PC needs this step.
7. **The screen locker counted as activity.** On the test PC, Xfce locks the screen after
   10 minutes. Locking the screen refreshed the app's "last active" time, although nobody
   touched the app: when the locker takes over the display, the window receives input
   events, most likely a mouse movement at the pointer's unchanged position. Sign-out came
   after about 25 minutes instead of 15 (AT-08). *Fix:* a mouse movement counts only when
   the pointer really moves. We checked that locking the screen no longer refreshes the
   time. The server-side timer, not the window, decides when 15 minutes have passed. Idle sign-outs are now written to the activity log. Lesson for TransAcct: test
   timeouts on the real desktop, with its locker and power settings, not only in tests.
8. **Restore failed on a large database.** A backup of 10,731 notes was refused as
   "damaged" during AT-11. The real error was a foreign key: the restore writes rows in
   batches of 200, and the notes batch filled up and was written before the batch holding
   their owners. Small test databases never filled a batch, so the tests passed. Nothing
   was lost: the restore runs in one transaction and had already saved a copy of the
   current data. *Fix:* each table's rows are written before the next table starts, and
   an error while writing is reported as a failed restore, not as a damaged file. A test
   now restores 650 notes and 230 log entries. Lesson for TransAcct: test backup and
   restore at full size.
9. **Two front-end details that tests did not show.** (a) LiveView gives a hook defined
   next to its component its full name only when `phx-hook` is written as plain text. The
   success messages set the hook name from code, so it was never found and the messages
   did not close by themselves. A test now checks the name in the rendered page. (b) The
   *Browse…* buttons are shown only inside the app window, by script; when the server
   redrew the form they were hidden again. The script now shows them again after each
   redraw. (c) After *New note* was opened with Ctrl-N from an open note, the cursor was not
   in the title, so the first thing typed was lost. The title field now takes the cursor
   whenever the editor changes to a new note.
10. **The window was taller than small screens.** It opened at 1180 × 780. On a
    1280 × 800 screen with the Xfce panel, or a 1366 × 768 laptop, the bottom of the
    window, with *Sign out* and the editor's *Save* bar, was off the screen. *Fix:* at
    start the window is fitted to the screen's free area and centred.
11. **The package carried old copies of the scripts.** The build reuses a cached work
    folder, and the copy step skipped the folder of built scripts and styles, so every
    build added its files to those of earlier builds. Only the newest were used, but all
    were shipped. *Fix:* the build now clears that folder and the old release first.
12. **A package built on Debian 13 did not start on Debian 12.** Programs built on a
    newer Debian ask for a newer C library (glibc) than older releases have. On a
    Debian 12 PC the shell and the Erlang runtime stopped at once with "GLIBC_2.39 not
    found". *Fix:* the package is now built on Debian 12 (glibc 2.36) with Erlang/OTP 27,
    and it starts on Debian 12 and on Debian 13. The build fails if any bundled
    program needs a newer glibc than Debian 12's. Lesson for TransAcct: build on the
    oldest release you support.
13. **Licences.** Tauri brings in five small Rust crates under MPL-2.0 (§7 of the proposal).
   We use them unchanged and the README says where their source is. We are waiting for
   your confirmation.
14. **The build needs the internet; the app does not.** Hex packages, Rust crates and the
   tailwind and esbuild binaries are downloaded during the build and cached between
   builds. For fully offline builds we would mirror them.

## 5. Limits and risks for TransAcct Desktop

- **Same-account access (NFR-08).** The guard stops other OS users, browsers and web pages.
  It cannot stop someone who already controls the signed-in OS account, because they can
  run the helper themselves. The app's sign-in remains the real control. Fixing this fully
  would need a system service and OS-level authentication.
- **Log immutability is enforced by the app.** A person with root access can still edit
  the database file. On PostgreSQL, database permissions or triggers can enforce it; on
  SQLite it cannot be enforced inside the file.
- **Search** uses `LIKE` and SQLite's `lower()`. Case folding covers English letters only.
  At TransAcct's data sizes, consider FTS5 on SQLite and `tsvector` on PostgreSQL behind
  one interface.
- **Amounts** cannot be negative and are capped at 11 digits of rupees. TransAcct will need
  signed amounts for credits and refunds.
- **WebKitGTK must be present on the PC.** If the aBCOS image lacks
  `libwebkit2gtk-4.1-0`, offline installs fail (AT-01). On stock Debian 13 it is already
  there: `task-xfce-desktop` recommends the `atril` document viewer, which depends on it.
  An image built without recommended packages, or without `atril`, would lack it. Please
  check the aBCOS image, or add the package to it.
- **Two OS users at once.** Each signed-in OS user gets their own backend on the same
  database. SQLite's WAL mode handles this. A database row makes sure only one daily
  backup runs.
- **Memory.** WebKitGTK alone takes about 280 MB (§3). On 4 GB PCs that run several
  programs at once, this is the figure to watch.
- **Dates follow the OS language.** Date fields use the format of the PC's language
  setting: month first on an `en_US` system, day first on `en_IN`. aBCOS should be set to
  `en_IN`.
- **The editor has no third-party packages.** The planned TipTap/ProseMirror editor
  needed npm packages, which this build does not use. The editor in 0.2.0 is our own
  plain JavaScript (`contenteditable` and the browser's editing commands) writing the
  same JSON shape, checked against a whitelist on the server. It covers the toolbar in
  the brief, but it has less polish than a mature editor library in edge cases such as
  pasting from word processors and editing inside tables. If TransAcct needs more, adopt
  TipTap (MIT) behind the same JSON format.
- **Terms of Service and Privacy Policy are drafts.** They describe how OSNotepad
  stores data and who can see it. The client's legal team must review them before any
  release.
- **Images are kept in the database** (5 MB each), so they go into every backup. Many
  large images will make backups bigger and slower.
- **Small items.** The helper passes on resource limits and open files from the shell.
  After a crash or power cut a `-wal` file stays next to the database; SQLite folds it
  back in on the next start (AT-10). A clean shutdown removes it.

## 6. Effort for Windows and macOS

The Elixir code and the Tauri shell carry over unchanged. The platform work is:

| Item | Windows | macOS |
| --- | --- | --- |
| Installer | Tauri `.msi` or NSIS | Tauri `.dmg`, signed and notarised by Apple |
| Elixir release | Built on Windows, with its own ERTS | Built per CPU (Intel, Apple silicon) |
| Keeping the database private (replaces the setgid helper) | A per-machine service account and folder permissions, or a Windows service | A privileged helper (`launchd`), or a per-user database |
| Webview | WebView2 (included in Windows 10 and 11) | WKWebView (built in) |
| Effort | **[TBD by OSWORKS]** | **[TBD by OSWORKS]** |

Keeping the database private is the main design work on each platform. The rest is build
and signing work.
