# Notepad PoC: Acceptance Test Results (AT-01 to AT-15)

**OS Works** · Draft, 16 Dec 2026

## Test machine

| | |
| --- | --- |
| Machine | KVM virtual machine: 2 vCPUs, 4 GB RAM, 20 GB disk |
| OS | Debian 13 (trixie) amd64, Xfce, LightDM. This stands in for aBCOS. |
| Preinstalled | `task-xfce-desktop`, `libwebkit2gtk-4.1-0`, `sqlite3` |
| OS users | `tester` (desktop user), `other` (second OS user for AT-12) |
| Package | `notepad-poc_0.1.0_amd64.deb`, built by `scripts/build-deb.sh` |

Our VM stands in for aBCOS. The client will repeat these tests on a real aBCOS PC.

## Results

| # | Test | Pass when | How we ran it | Result |
| --- | --- | --- | --- | --- |
| AT-01 | Install the .deb on a fresh PC with no internet | App installs and appears in the menu | VM on QEMU user networking with `restrict=on`: no DNS, no default route (`curl` fails with "Could not resolve host"). `apt-get install -y ./notepad-poc_0.1.0_amd64.deb`; checked Xfce menu → Office | **Pass.** Installed in 2.8 s with no network. *Notepad* appears under Applications → Office. The helper is `root:notepad 2755`, `/var/lib/notepad-poc` is `2770 root:notepad`, and the secret is `0640 root:notepad`. |
| AT-02 | First launch | Asks to create Admin; no default login works | Launched from the menu; tried `admin`/`admin` and similar | **Pass.** The first launch shows *Set up Notepad*. The `users` table was empty before setup. After setup, `admin`/`admin`, `admin`/`password` and `root`/`root` were all refused, and each failure was logged as `sign_in_failed`. |
| AT-03 | Admin creates two Users; each adds notes | Each User sees only their own notes; Admin sees all | Through the app window | **Pass.** Admin created `priya` and `ravi`. Each saw only their own notes ("Only you can see your notes"). Admin's *All notes* showed every user's notes, with an Owner column and one total. |
| AT-04 | A User forges a request for another user's note | Refused, and the attempt is not saved | Automated tests (`notes_test.exs`; `notes_live_test.exs` sends a forged `save` event naming another note id and owner over the LiveView socket). In the VM: the installed release (`bin/notepad eval`) called `get_note`, `update_note` and `delete_note` as `priya` on `ravi`'s note against the live database. The window has no developer tools, so a request cannot be forged from it. | **Pass.** All three calls returned `{:error, :forbidden}`. The note was unchanged (same title, amount and `updated_at`). Each attempt was logged as `access_denied` with the action. Tests pass on SQLite and PostgreSQL. |
| AT-05 | Enter amounts 0.10 and 0.20 | List total shows exactly 0.30 | Through the app window | **Pass.** `priya` entered 0.10 and 0.20. The total shows **₹0.30**. Amounts are stored as integer paise (10 and 20). |
| AT-06 | Edit and delete notes | Activity log shows who, when, old and new values | Admin → Activity | **Pass.** `ravi` edited a note (title and amount) and deleted another. Admin → Activity shows `ravi`, the time, old → new for each changed field, and the deleted note's last values. |
| AT-07 | Wrong password 5 times | Username locked for 5 minutes; attempts in the log | Through the sign-in screen | **Pass.** After 5 wrong passwords: "Too many wrong passwords. This username is locked for 5 minutes, until 16:01." The correct password was refused while locked. The log shows 5 `sign_in_failed` entries (the last marked `now locked`) plus one marked `locked`. At 16:01:45 the correct password worked and the counter was cleared. |
| AT-08 | Leave the app idle 15 minutes | User is signed out | Wall-clock wait with the window open, the desktop's own screen locker active (Xfce locks after 10 minutes) | **Pass after a fix.** First run: `priya` was signed out and the window showed the sign-in page with "You were signed out after 15 minutes without activity", but only after about 25 minutes, because locking the screen at 10 minutes counted as activity. Fixed (only real pointer movement counts) and re-run on the rebuilt package: locking the screen no longer refreshes the session; the sign-out comes at 15 minutes and is logged as `sign_out` (reason `idle`). |
| AT-09 | Open the app's local address in a web browser | No access to data | Firefox and `curl` against the backend port | **Pass.** The backend listens on `127.0.0.1` only. Not reachable on the VM's LAN address. Every page (`/`, `/login`, `/setup`, `/notes`, `/users`, `/desktop/auth?t=…`) returns **403** "Notepad can only be used from its own window" in Firefox and `curl`, also with a spoofed `Host` header. A websocket from another origin is refused (403). A same-origin websocket connects but cannot join a view without a session token, which only a page that was let in carries. |
| AT-10 | Kill the app or cut power while saving, then restart | Database opens; no corruption; last committed note present | Two runs, each during a loop that creates notes as `ravi` (500-character bodies) and prints each committed id: (1) `kill -9` of the backend; (2) a power cut: the VM was reset through QEMU (`system_reset`, no shutdown) after 303 printed commits. Then restarted, `PRAGMA integrity_check`, and counted notes against their `note_create` log entries. | **Pass.** Both times: `integrity_check` = ok, and the app started normally. `kill -9`: the last printed note (id 428) is present. Power cut: the last printed note (id 10731) is present, and so is id 10732, which was committed before the reset but not yet printed. Every note has its log entry (304 notes, 304 `note_create` entries, no stray entries), because each save and its log entry are one transaction. The files kept mode `0660 tester:notepad`. SQLite runs with WAL and `synchronous=FULL`. |
| AT-11 | Back up to USB, add notes, restore | Data returns to the backup point; pre-restore copy kept | A virtual USB stick, mounted by the desktop as `/media/tester/BACKUPUSB`, with 10,731 notes in the database. Admin → Backup → *Make backup* to the stick. Then three notes added as `ravi`. Then Restore → the file on the stick → *Check this file* → typed `RESTORE` → *Restore*. | **Pass after a fix.** The backup took 1.5 s (1.1 MB file: 3 users, 10,731 notes, 783 log entries). First restore attempt: refused as "damaged", with nothing changed and the pre-restore copy written. The cause was ours: the restore wrote notes before it had written their owners once more than 200 rows were waiting. Fixed, with a test that restores 650 notes and 230 log entries. On the rebuilt package the restore took 2.3 s. After it: 10,731 notes, the three later notes gone, 3 users, the log as in the backup plus one `restore` entry naming the file and the pre-restore copy. The pre-restore copy is in `/var/lib/notepad-poc/backups/pre-restore/`. Everyone was signed out, and the window showed the sign-in page with the name of that copy. `integrity_check` = ok. |
| AT-12 | Sign in as a different OS user and open the app | Same data and logins; DB file not readable by that user | OS user `other` (not in group `notepad`): `cat`, `ls`, `cp` and `sqlite3` on the data. Then started the app as `other` (on `tester`'s desktop through `xhost`; not a separate graphical login) while `tester`'s copy was still running, signed in as `ravi` and added a note. | **Pass.** All direct access is refused ("Permission denied"; `sqlite3`: "unable to open database file"). In the app, `other` got the same sign-in screen (no setup), same logins, and the new note was saved (two backends on one WAL database). The files stay `0660 tester:notepad`. Closing the window stopped that backend. |
| AT-13 | Load 10,000 notes | List opens and search returns within targets | `mix run priv/repo/load_test_seed.exs` in the release (10,000 notes over two users, 0.8 s), so the database held 10,733 notes. Timed as Admin from the click until the list area stopped changing on screen, three runs each. | **Pass.** Open *All notes*, first page: 0.38, 0.39 and 0.41 s. Search for "smoke" (2 matches out of 10,733): 0.64 and 0.67 s from the last key press, including the search field's 300 ms wait for more typing. Both are well under the 2 s target. |
| AT-14 | Run the test suite against PostgreSQL | All tests pass with configuration changes only | `NOTEPAD_DB=postgres mix test`, locally and in CI | **Pass locally:** `NOTEPAD_DB=postgres mix test`: 3 doctests, 126 tests, 0 failures (SQLite: the same). **CI:** on the first push, the `Tests (sqlite)` and `Tests (postgres)` jobs passed. The desktop shell job stopped at its formatting check, which also checked ElixirKit's own code; the check now covers only our crates, which takes effect on the next push. |
| AT-15 | Uninstall | App removed; data kept until the documented removal step | `apt remove`, check data; reinstall; then `apt purge`. Run on the final package in a clean Debian 13 container, after the test VM was lost to a host restart. | **Pass.** `apt remove`: `/usr/bin/notepad-poc` and `/usr/lib/notepad-poc` are gone; the database, the backups folder, `/etc/notepad-poc/secret_key_base` and the `notepad` group are kept. Reinstalling over the kept data keeps the note and the same secret, and tightens the database file to `0660 root:notepad`. `apt purge`: `/var/lib/notepad-poc`, `/etc/notepad-poc`, the `notepad` group and the helper's `dpkg-statoverride` entry are all removed. |

## Measurements (NFR-05)

| What | Target | Result |
| --- | --- | --- |
| Cold start, launch to sign-in screen | < 10 s | **Pass.** First start after a VM reboot: 2.7–4.6 s (three runs: 4.63, 2.68, 3.25 s). Started again with the files in memory: 1.9–2.7 s (2.68, 1.87, 2.18 s). |
| RAM, shell + backend + webview, 10,000 notes | < 400 MB | **Not met: about 485 MB** (PSS, mean of several samples, Admin signed in with 10,733 notes listed). WebKit's web process 247 MB, Erlang backend 107 MB, Tauri shell 92 MB, WebKit's network process 36 MB. See the findings report, §3. |
| Install size | — | `.deb` 15.5 MiB (16,228,142 bytes); installed 36.7 MB (`Installed-Size` 36,688 KB). Built on Debian 12 (bookworm) so one package runs on Debian 12 and 13. |
| List of 10,000 notes, first page | < 2 s | **Pass.** 0.38–0.41 s (AT-13). |
| Search across 10,000 notes | — | 0.64–0.67 s, including the 300 ms typing wait (AT-13). |
| Backup and restore, 10,731 notes | — | Backup to USB 1.5 s (1.1 MB file); restore 2.3 s, from the click until the restore was logged (AT-11). |

After the interface was redesigned, AT-03, AT-05 and AT-06 were run again on the new
screens and passed: `ravi` sees only his own notes and no admin pages; 0.10 + 0.20 shows a
total of ₹0.30; an edit and a delete show in Activity with old → new values.

The package is now built on Debian 12 (bookworm), and the build refuses any bundled binary
that needs a glibc newer than 2.36. A first start no longer fails with "database is locked":
the database is switched to WAL when it is created. In 5 clean start runs (3 on Debian 12,
2 on Debian 13) the app reached the setup screen each time, with no lock or glibc errors.

## Version 0.2.0: what changed and what must be re-run

0.2.0 adds autosave, formatted text, a side panel with version history, pin and star,
images in notes, a new sign-in page with Remember me and a password eye, and Terms and
Privacy pages. The results above are for 0.1.0. These tests touch the changed parts and
must be run again on 0.2.0 before sign-off:

| # | What changed |
| --- | --- |
| AT-01, AT-15 | New package `notepad-poc_0.2.0_amd64.deb`. Installing it over 0.1.0 upgrades in place; the new tables are added on the first start and existing notes are kept. |
| AT-04 | The forged request is now an `autosave` event naming another note id and owner (`notes_live_test.exs`). It changes only the user's own note; the body is always rebuilt from the content on the server. |
| AT-03, AT-13 | The list is newest first (FR-09). A *Pinned first* sort is offered beside the note count; it is off unless the user picks it. |
| AT-06 | Edits are saved as you type. Each save writes a `note_update` entry with old and new values in the same transaction as the note (FR-12). Activity shows the saves of one edit session as **one row** (first value → last value, the session's start and end time, and the number of saves); paging counts that row once. |
| AT-10 | Killing the app while typing: every save that was committed has its log entry; the open session is closed on the next start. Count `note_update` entries against saves as for `note_create`. |
| AT-11 | Backups now also hold versions, pins and stars, and images. Backups made by 0.1.0 still restore. |
| AT-14 | Run the full suite on PostgreSQL again. |
| AT-01, AT-03, AT-06, AT-11 (review 2, 18 Dec) | **Second review of 18 Dec.** Sign-in has no "Forgot password?" link (the Admin resets passwords), and field, eye, search and menu icons render at their designed 14–16 px. The editor offers 8 bundled OFL fonts (Noto Sans, Noto Serif, Noto Sans Mono, Lato, Quicksand, Carlito, Caladea, Liberation Serif); notes using the older three keys still open. The Saved chip is smaller, the side panel button is a chevron, and icons have no coloured box or circle. Profile uses the full width in three columns (two below 1400 px, one below 900 px). **Email and phone were removed at client request**: a migration drops both columns, and old backups still restore while old log entries keep their values (FR-13). The brand reads "Notepad / By OSWORKS" in the sidebar, sign-in and legal pages. Terms (14 sections) and Privacy (13 sections) were rewritten for Notepad with the office@osworks.in contact, a Grievance Officer and Indian law, and both end with a footer linking the other page and Sign in or Back to Notepad. |
| AT-05 (review, 18 Dec) | **Amount hidden from the UI at client request (18 Dec 2026).** The ₹ box under the title and the list total are gone, so AT-05 can no longer be run through the window and is withdrawn with FR-11. Amounts already entered are still stored as integer paise, kept on every save, shown in History and the Activity log, and included in backups. |
| AT-03, AT-06, AT-11 (review, 18 Dec) | A **Profile** tab opens the Account page: photo (PNG, JPEG or WebP, up to 2 MB), first and last name, how the name is shown, email, phone and a short bio, with the password change beside them. Each profile save writes a `profile_update` entry with old and new values; a photo change writes `photo_change`. Photos are kept in the database and are part of backups; backups made before this still restore. The app font is now Noto Sans (bundled, OFL). Terms and Privacy are plain pages, and the company is written OSWORKS. The Activity log shows profile and photo changes in plain words. |
| AT-03 (review, 18 Dec) | A note opened by its address (after a reload, or from another page) now keeps its place in the newest-first list (FR-09); before, its row moved to the bottom. |
| AT-03, AT-06 (review, 17 Dec) | The side panel starts closed after every sign-in and opens only from its button or Ctrl+. The pin icon is a pushpin. A failed save shows its real reason (never "please check the note"), small structure slips are repaired and saved, database or timeout trouble is retried, and failures go to `~/.local/state/notepad-poc/notepad.log`. Terms and Privacy were updated to match and redesigned. |

