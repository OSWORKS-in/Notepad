# OSNotepad: Acceptance Test Results (AT-01 to AT-15)

> The rows below keep the names in use when each test was run. Since version 0.6.1 the app is **OSNotepad**, by
> osworks.in.

**OSWORKS** · Draft, 16 Dec 2026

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
| AT-01, AT-03, AT-06 (0.2.1, 19 Dec) | **Version 0.2.1.** The Linux file is now named like the other installers, `OSWORKS-Notepad_0.2.1_amd64.deb`; the package inside is still `notepad-poc`, so installing it over 0.2.0 upgrades in place. The Account card fills the page across and down on every tab (Profile, Sign-ins, Appearance, About). In the Activity log the filters, the column headings and the pager stay in place and only the entries scroll. Ctrl+K and Ctrl+N work again on the notes screen (0.2.0 took the always-present sign-out dialog for an open one and ignored them), also with Caps Lock on or a non-Latin keyboard layout. |
| AT-01, AT-03, AT-06 (review 4, 18 Dec) | **Fourth review of 18 Dec.** The Details panel has Outline, Info and History only: the Images tab is gone (images in notes are unchanged, kept for History restores and included in backups). The window opens maximized and the page zooms out a step on small screens (0.9 around 1536×864, 0.8 at 1366×768, set again when the window moves to a screen with another scale). The editor toolbar never wraps to a second row: as the editor narrows its buttons get smaller, then Insert, image, divider and Clear formatting, then strikethrough, inline code, checklist and the indents, then undo, redo and the font, and last the colours move into a **More** (`⋯`) menu. Boxes, cards and grids sit closer together (8 px between boxes). **All transitions and animations were removed**: pages, menus, dialogs and the side panel appear at once and buttons do not move when pressed; only the loading spinners and the top loading bar remain. Also fixed: a fresh install could fail on its first start ("no such column: email") because SQLite migrations ran on several connections; they now run on one before the app starts. |
| AT-01, AT-03, AT-06 (review 3, 18 Dec) | **Third review of 18 Dec.** Terms and Privacy show only the Notepad logo and name at the top left (no "Back to Notepad" or Print; the footer link goes back) in smaller type, and the sidebar no longer ends with Terms, Privacy and the version (they stay in **Account → About** and on the sign-in page). Boxes sit closer together and nearer the window edges, corners are 4, 6 or 8 px, buttons press in slightly, and screens, notes and Account tabs fade in (all cut to 1 ms with reduced motion). A **Windows installer** can now be built (`scripts/build-windows.ps1` or the manual *Windows build* workflow); it keeps notes in `C:\ProgramData\OSWORKS Notepad`, shared by all Windows users of the PC (see `docs/windows-build.md`). These acceptance tests were run on Debian only. |
| AT-01, AT-03, AT-06, AT-11 (review 2, 18 Dec) | **Second review of 18 Dec.** Sign-in has no "Forgot password?" link (the Admin resets passwords), and field, eye, search and menu icons render at their designed 14–16 px. The editor offers 8 bundled OFL fonts (Noto Sans, Noto Serif, Noto Sans Mono, Lato, Quicksand, Carlito, Caladea, Liberation Serif); notes using the older three keys still open. The Saved chip is smaller, the side panel button is a chevron, and icons have no coloured box or circle. Profile uses the full width in three columns (two below 1400 px, one below 900 px). **Email and phone were removed at client request**: a migration drops both columns, and old backups still restore while old log entries keep their values (FR-13). The brand reads "Notepad / By OSWORKS" in the sidebar, sign-in and legal pages. Terms (14 sections) and Privacy (13 sections) were rewritten for Notepad with the office@osworks.in contact, a Grievance Officer and Indian law, and both end with a footer linking the other page and Sign in or Back to Notepad. |
| AT-05 (review, 18 Dec) | **Amount hidden from the UI at client request (18 Dec 2026).** The ₹ box under the title and the list total are gone, so AT-05 can no longer be run through the window and is withdrawn with FR-11. Amounts already entered are still stored as integer paise, kept on every save, shown in History and the Activity log, and included in backups. |
| AT-03, AT-06, AT-11 (review, 18 Dec) | A **Profile** tab opens the Account page: photo (PNG, JPEG or WebP, up to 2 MB), first and last name, how the name is shown, email, phone and a short bio, with the password change beside them. Each profile save writes a `profile_update` entry with old and new values; a photo change writes `photo_change`. Photos are kept in the database and are part of backups; backups made before this still restore. The app font is now Noto Sans (bundled, OFL). Terms and Privacy are plain pages, and the company is written OSWORKS. The Activity log shows profile and photo changes in plain words. |
| AT-03 (review, 18 Dec) | A note opened by its address (after a reload, or from another page) now keeps its place in the newest-first list (FR-09); before, its row moved to the bottom. |
| AT-03, AT-06 (review, 17 Dec) | The side panel starts closed after every sign-in and opens only from its button or Ctrl+. The pin icon is a pushpin. A failed save shows its real reason (never "please check the note"), small structure slips are repaired and saved, database or timeout trouble is retried, and failures go to `~/.local/state/notepad-poc/notepad.log`. Terms and Privacy were updated to match and redesigned. |


## Version 0.3.0: Change request, Phase 1 (password reset and Admin recovery)

The change request of 19 Dec 2026 asks that nobody is locked out for good, and that an Admin never knows another
user's password. 0.3.0 delivers the parts that work **offline**:

- **A. Temporary passwords.** An Admin's reset, and every new user, gets a temporary password (`WORD-1234-WORD`),
  shown once. It works for one sign-in within 7 days, and then the user must choose their own.
- **D. Support recovery tool.** Run by OSWORKS technical support on the computer itself, with administrator rights
  (OSWORKS's internal support guide).
- **E. Help.** A **Forgot password?** page, a second-Admin warning on Users, and a tip on the setup page.

This brings back a *Forgot password?* link on sign-in (review 2 of 18 Dec removed it). The link opens a help page;
it does not reset anything by itself.

Registration and recovery keys (B, C) are **Phase 2**, because they need the OSWORKS service, email and a legal review.
RT-07 to RT-13 and RT-17 belong to Phase 2. RT-17's "no network use" already holds, because Phase 1 adds no network
use.

| # | Test | Pass when | How we run it | Result |
| --- | --- | --- | --- | --- |
| RT-01 | Admin resets Priya's password | Temporary password shown once; Admin never types one; Priya signed out; `password_reset` logged | `admin_live_test.exs` (CR-A1), `accounts_temporary_test.exs`; then Users → Password → *Create temporary password* in the window | **Pass.** Automated tests pass. In the browser (19 Dec, 1366×768): a confirmation, then a panel with a `WORD-1234-WORD` password and Copy; Done hides it for good. Priya's previous password stopped working at once. The log shows `password_reset` with `temporary true` and her username only. |
| RT-02 | Priya signs in with it and tries to open notes, or types a notes address | Only *Choose your password* is reachable | `password_controller_test.exs`: `/`, a new or existing note, Account, Users, note images and photos all redirect, and a live screen will not mount; then in the window | **Pass.** Automated tests pass. In the browser, Priya's sign-in (typed in lower case) opened *Choose your password*; `/`, `/notes/new`, `/account` and `/admin/users` each came back to it. |
| RT-03 | Priya enters the temporary password as her new one | Refused | `password_controller_test.exs`, `accounts_temporary_test.exs` | **Pass.** Automated tests pass. In the browser: "choose a password that is different from the temporary one". A second try on the same form then worked (found and fixed while testing: the form shown again had turned into a PUT). |
| RT-04 | Priya sets a new password | Works; temporary password no longer works; `password_set` logged; no password in the log | `accounts_temporary_test.exs`, `password_controller_test.exs`; then Activity in the window | **Pass.** Automated tests pass. In the browser the notes opened, the temporary password was then refused, and Activity shows `password_set` with no details. No password appears anywhere in the log. |
| RT-05 | Temporary password not used for 7 days | Refused; Admin can reset again | `accounts_temporary_test.exs` sets the expiry in the past; sign-in says "This temporary password has been used or has expired" (`session_controller_test.exs`) | Automated: pass |
| RT-06 | New user's first sign-in | Must choose their own password | `admin_live_test.exs` (CR-A5): Add user asks only for a username and role; then sign in as the new user in the window | **Pass.** Automated tests pass. In the browser, a new user shows a *Temporary password* tag until they choose their own, and a new Admin added from the warning got a temporary password too. |
| RT-14 | Run the recovery tool without, then with, administrator rights | Refused without; with rights, temporary password set; `admin_recovery` logged with the OS user | `release_test.exs` (CR-D1: the script refuses a non-root user); the installed `.deb` in a Debian 13 container | **Pass.** Automated tests pass. Package `OSWORKS-Notepad_0.3.0_amd64.deb` in a throwaway Debian 13 container: without administrator rights it was refused (exit 1). With them, it gave the chosen Admin a temporary password; declining, choosing a non-Admin, or asking for a new Admin while an Admin is active changed nothing. The password signed in once, then gave `temporary_expired`. Each run logged `admin_recovery` with the OS user who ran it. How to run it is in OSWORKS's internal support guide, not here. No password text in the data folder, and the database stayed `tester:notepad` 0660 with no root-owned files. |
| RT-15 | User clicks *Forgot password?* | Told to ask their Admin | `session_controller_test.exs` (CR-E1); then in the window | **Pass.** Automated tests pass. In the browser, *Forgot password?* sits beside Remember me and opens a page with the User and Admin answers and Back to sign in. |
| RT-16 | Only one active Admin | Users page shows the warning | `admin_live_test.exs` (CR-E2): shown with one Admin, gone with two | **Pass.** Automated tests pass. In the browser, the warning showed with one Admin, its *Add an Admin* button opened Add user with the role Admin, and the warning went away once there were two. |

"In the browser" means the app run from source in headless Chrome on Debian 12, with a scratch database. The same
steps in the installed app's window are still to be run before sign-off. The Windows and macOS recovery tools are
checked by installing those builds; the Debian runs above don't cover them.

## Version 0.4.0: Change request, Phase 2 (registration and recovery keys)

0.4.0 adds parts **B** (optional registration with OSWORKS) and **C** (recovery keys). With them, the Admin who
registered can get back in alone, with a key emailed when they registered. Phase 1's temporary passwords and support
tool stay as the fallback.

- **B. Registration.** **Account → Registration**, offered after setup (with *Skip for now*) and by a banner that
  can be hidden for 30 days. The Admin gives an email, an optional business name, and consent. A 6-digit code
  confirms the email; it lasts 10 minutes and allows 5 tries. The email can be changed, and the install
  unregistered, at any time. Offline, each step says so and changes nothing.
- **C. Recovery keys.** 20 characters (100 bits), emailed by the service and never stored by it; Notepad keeps a
  SHA-256 only. **Forgot password?** shows the masked email and *Use recovery key*. A key sets a new password, signs
  out that Admin's sessions, switches the Admin back on, and is replaced by a new one. After 5 wrong keys, recovery
  waits 15 minutes; every wrong key is logged.
- **Network use (NFR-02, NFR-10 as changed).** Only registration calls, plus one call to send a held key. See
  `docs/registration-api.md`.

- **New package name.** On Linux the package is now `osworks-notepad` (it was `notepad-poc`): menu entry
  *OSWORKS Notepad*, folders `/usr/lib/osworks-notepad`, `/var/lib/osworks-notepad`, `/etc/osworks-notepad`, and the
  group `osworks-notepad`. It replaces `notepad-poc` and moves its notes and secret across. Windows and macOS already
  used *OSWORKS Notepad*. Backups keep their file header, so backups made by earlier versions still restore.

The key email can fail, for example offline. The new key is then shown once and held in Notepad's database until
the service accepts it, and then deleted. That short window is the one exception to RT-08, and is raised with the
client for confirmation.

"In the browser" means, as above, headless Chrome on Debian 12: Notepad from source with a scratch database, and the
registration service on this PC with its development mailbox and a throwaway PostgreSQL. RT-17 ran the production
build instead, with the real service address (`https://register.osworks.in`), which is not live yet.

| # | Test | Pass when | How we run it | Result |
| --- | --- | --- | --- | --- |
| RT-07 | Admin registers | Code emailed; 5 wrong codes cancel it; right code registers; key emailed | `registration_test.exs`, `registration_live_test.exs`; then against the local service | **Pass.** Automated tests pass. In the browser the code reached the service's mailbox; wrong codes counted down from 4 tries left, and the 5th said the code had expired; *Send a new code* sent a different code, which registered the install; the key email arrived (in groups of 4) and the key was not shown on screen. |
| RT-08 | Look for the key | Notepad's DB holds only `key_hash`; the service's DB and logs hold no key | `registration_test.exs`, `registration/log_test.exs`; the service's own tests; then both databases and logs after RT-07 | **Pass.** Notepad's row held a 64-character `key_hash` and an empty outbox; no table held the key, with or without dashes. The service's tables and log held no key. Notepad's *debug* log (development only; the installed app logs warnings) did show the key, in Ecto's query parameters and Phoenix's request parameters. Found here and fixed: those writes are kept out of the query log, and `key` and `code` are now filtered parameters. `log_test.exs` checks both. |
| RT-09 | Admin forgets the password and uses the key | Masked email on *Forgot password?*; new password works; old key refused; new key emailed; `recovery_key_used` logged | `recovery_controller_test.exs`; then in the browser | **Pass.** Automated tests pass. In the browser *Forgot password?* showed `me•••@example.com` and *Use recovery key*; the key, typed in lower case with spaces, was accepted; the new password signed the Admin in; a new key was emailed; the old key was refused ("That key is not right"); `recovery_key_used` was logged. |
| RT-10 | 5 wrong keys | Recovery waits 15 minutes; 5 `recovery_key_failed` entries | `registration_test.exs`, `recovery_controller_test.exs`; then in the browser | **Pass.** Automated tests pass. In the browser the 5th wrong key gave "Too many tries. Try again in 15 minutes.", and the right key had to wait too; 5 `recovery_key_failed` entries were added, shown red in Activity (the refused right key added one more, with the reason `locked`). Password sign-in still worked. |
| RT-11 | Recover with the service stopped | Key shown once; sent and deleted at the next Admin sign-in with the service back | `registration_test.exs`, `recovery_controller_test.exs`; then with the local service stopped and started | **Pass.** Automated tests pass. With the service stopped, recovery showed the new key once, with the could-not-email note; it was not shown again; the outbox held exactly that key. With the service started again, the Admin's next sign-in sent it and emptied the outbox. |
| RT-12 | Change the email, then unregister | Code to the new address; new key; old key refused; unregister deletes the service's row and no key works | `registration_test.exs`, `registration_live_test.exs`; then against the local service | **Pass.** Automated tests pass. In the browser a code went to the new address, then a new key; the stored hash changed; the service held the new address; the old key was refused. Unregister (after its confirmation) deleted the service's row and the local row; *Forgot password?* no longer offers a key, and `/recover` sends you back to it. |
| RT-13 | Set up with no internet | *Skip for now* works; Notepad works; the banner shows | `registration_live_test.exs`; then with the service stopped | **Pass.** Automated tests pass. Setup went on to the registration offer; *Register* said "No internet connection. Try again later." and changed nothing; *Skip for now* opened the notes, with the banner showing. Found here and fixed: *Skip for now* used to hide the banner for 30 days. |
| RT-17 | Use Notepad for a session without registering | No network connections | A production build of Notepad, its sockets read with `ss` every 50 ms (strace is not installed on this PC) | **Pass.** Through first start, setup with *Skip for now*, notes, Account, Users, Activity, Backup, Privacy, Terms and a minute idle, Notepad opened no connection except its own window port. *Register* opened none either, because that address does not resolve yet (the name lookup runs in a helper process, which was not sampled). A second run, pointed at an unreachable address, saw exactly one connection, at the *Register* click, so the sampling does catch them. |
| AT-15 | Upgrade from `notepad-poc`, remove and purge | Notes and secret move across; old package left as config only; purging it leaves the new data and group; Notepad open stops the install | Debian 13 container (`debian:trixie-slim`), with and without ptrace rights: the 0.4.0 `notepad-poc` package with a real database, then the new package | **Pass.** With the old backend running, the install stopped with "Notepad is open" and no note moved (apt had already removed the old program files; the next install finished the job). With it closed: the database and secret moved to the new folders unchanged and given the group `osworks-notepad`, the helper was registered setgid with the new group, and the new release read the old row and wrote a new one. `apt purge notepad-poc` deleted only the old `notepad` group. Remove kept the data; purge deleted data, secret, group and statoverride. A fresh install on a clean system set everything up again. |

## Version 0.5.0: export formats, single and selected export, steadier sidebar, verified tick

0.5.0 answers four requests from the client's review of 0.4.0.

- **Export.** Notes export as **PDF**, **Word** (`.docx`), **Excel** (`.xlsx`) or **CSV**. The open note has its own
  Export button, which saves just that note, named after it (`12 - Rent receipt.pdf`). Notes can be ticked in the list;
  *Export* in the selection bar saves just those. The top-bar Export saves every note the user can see. Several notes
  as PDF or Word come as one `.zip` with a file per note; as Excel or CSV, one sheet with a row per note. The text keeps
  its headings, lists, tables, images, colours and fonts in PDF and Word. Amounts show as `₹12,34,567.50`, and dates
  in local time. PDFs are made inside Notepad by a small bundled tool (Typst), with no network use. Tamil and Hindi
  fonts ship with Notepad, so they print on any computer.
- **Sidebar.** Moving between Notes, Account and the Admin pages no longer reloads the page, so the sidebar stays
  still. The Admin-only check is now made by each Admin page.
- **Verified tick.** The Admin whose email is registered shows a blue tick beside their name in the sidebar, the
  Account header and the Users list. It goes when the install is unregistered.
- **Registration tab.** The registered state now uses two columns, like the Register form: the details on the left,
  *How recovery works* on the right.

**Changed on 22 December 2026, before release**, after the client tried 0.5.0:

- **One note is one file, several are a `.zip`.** With a note open, the top-bar *Export* saves that note as one file in
  the chosen format, never a `.zip`. With no note open it saves the ticked notes, or every note, as one `.zip` with a
  file per note, for every format: Excel and CSV no longer put several notes on one sheet. Exporting a single note (one
  ticked, or the only note) gives a plain file.
- **Format tiles.** The four formats are one row of tiles with an icon; the chosen one is ticked.
- **No ticking notes in the list** (changed later the same day). The tick box on each note and the "N selected ·
  Export · Clear" bar are gone. Export is two buttons only: the top-bar *Export* (the open note as one file, or every
  note as a `.zip` when none is open) and the open note's own *Export*. ET-02 and the ticked cases in ET-09 to ET-11
  describe the earlier build; see ET-14.
- **Send a new recovery key** (added later the same day). A registered Admin reported that only the code email
  arrived, not the key email. The key email was sent (checked against the local service: both emails arrive); one
  lost email had no way back. The registered Admin can now click *Send a new recovery key* under Account →
  Registration: after a confirmation, a new key is emailed, the old one stops working, and `recovery_key_sent` is
  logged. If the email cannot be sent, the key is shown once, as at registration. See RT-18.
- **A held key is emailed by itself** (added later the same day). A key whose email failed used to be sent again only
  when Notepad started or an Admin signed in, so an Admin who had forgotten their password could wait for ever. Notepad
  now tries again every 5 minutes while it is open. While no key is held, nothing is sent. See RT-19; RT-11 describes
  the earlier build.
- **Review of 22 December, later the same day** (screenshots from the client):
  - The Users page warning now reads "An additional Admin can be added, so access can be restored if a password is
    forgotten and recovery fails."
  - The registered email is masked further, domain included: `ar•••@e•••.in` instead of the full domain, on the forgot
    password page, in messages and in new activity log entries. Older entries keep what they stored (FR-13).
  - Terms and Privacy have a **Back** button at the top right again ("Back to Notepad", or "Back to sign in" when signed
    out). It returns to the page that linked there, e.g. Account → About. This reverses the "no Back to Notepad at the
    top" of the third review of 18 Dec, at the client's request; that row is left as it was.
  - Activity shows a note edit as "Changed: Title, Body…" only, without the old and new text. The log still stores both
    (FR-13); only the display changed.
  - The registration service's emails (verification code, recovery key) are white HTML emails with the OSWORKS logo,
    and after registration a third email thanks the Admin for registering Notepad. This is a change to the service only.
- **Sidebar photo.** The photo is loaded at once, not lazily, and is loaded again if it comes up broken after a page
  change.
- **Terms and Privacy** describe the four formats, the activity log entries for exports, the verified tick and how
  OSWORKS support restores Admin access, without the command.
- **Review of 22 December, evening** (three pictures from the client):
  - **Account** is laid out like the client's example: a menu down the left (Profile, Change password, Sign-ins,
    Appearance, Registration for Admins, About), and on Profile a large photo with a **⋮** button for *Change photo*
    and *Remove photo*, the name with the role beside it, the fields in two columns, and *Save changes* at the bottom
    right, pale until something is changed. On a narrow window the menu becomes a row of tabs. Nothing else on the page
    changed.
  - **Avatars.** Anyone without a photo is shown as a white person on a coloured circle instead of a letter. The colour
    comes from the username, so each user keeps their own (ten colours).
  - **Format tiles** are smaller, one row of icon and name, with a file icon for each format (PDF red, Word blue, Excel
    green, CSV teal). ET-13 describes the earlier tiles.
  - **Excel and CSV are laid out like the note**, not as one row. Each file starts with the details (Title, Owner,
    Amount (₹), Created, Updated), then the note line by line: headings, list items with their bullet, number or tick
    box, quotes and code indented, and each table as real cells, one per column. In Excel the sheet is named after the
    note, the amount is a number and the dates are dates, headings are bold and larger, tables have borders and a bold
    header row, and the page fits the width when printed. CSV keeps its formula guard. ET-05 and ET-10 describe the
    earlier one-row layout; see ET-15.
  - **Exports can be imported again.** Word, Excel and PDF exports carry the note inside the file (title, amount,
    text with its formatting, pictures).
  - **Import** (new). *Import* beside *Export* takes **one** PDF, Word (.docx), Excel (.xlsx) or CSV file, up to 20 MB,
    and makes a new note of it; there is no bulk import. A file Notepad exported comes back as it was. Any other file is
    converted: Word headings, bold, italic, alignment, lists, tables and pictures; each Excel sheet as a table; a CSV as
    a table; a PDF's text as paragraphs and lists. Every import is logged as `note_import` with the file's name and
    format. Files that cannot be read (wrong content for the name, a scanned or locked PDF, a file too large) are
    refused with a reason and nothing is saved. See ET-16 to ET-19.
  - **Terms and Privacy** describe import, and that exported files carry the note so anyone with the file can read it.
- **Review of 22 December, night** (five pictures from the client):
  - **Verified tick.** Clicking or pointing at the blue tick (sidebar, Account, Users) shows a small "Verified" tooltip
    that fades in. It also opens with Enter or Space, and goes by itself, on a click elsewhere or with Escape. In the
    sidebar, clicking the tick no longer opens Account; the rest of the row still does.
  - **Terms and Privacy** no longer have "Back to sign in" or "Back to Notepad" at the bottom. The Back button at the top
    right stays.
  - **Registration** opens without movement. The fade when the tab opened is gone.
  - **Importing a PDF** keeps its layout: larger lines become headings, wrapped lines become whole paragraphs (also
    across pages), bullets and numbers become lists, bullets drawn as shapes included, and centred, right-aligned and
    indented text stays so. Page headers, footers and page numbers that repeat are left out. This replaces the "come
    back as plain lines" of ET-17. Tables in a PDF still come in as lines of text.
  - **Importing a Word file** keeps the spaces between words, numbers on through the whole document instead of starting
    again at 1, and writes numbers such as "1.2" as they are. Runs of empty lines become one, and wide indents and tabs
    are reduced.
  - **Long titles** wrap onto more lines instead of being cut off.
  - Checked in the browser with a three-page PDF and a Word file made for this: both laid out as described, and each
    note's PDF, Word and Excel export came back the same when imported again. Not yet tried in the installed app.

"In the browser" means headless Chrome at 1366×768 on Debian 12, with Notepad from source, a scratch database and the
PDF tool built from this branch. "Opened in LibreOffice" means LibreOffice in a Debian 13 container
(`debian:trixie-slim`), converting the files to PDF and reading the result.

| # | Test | Pass when | How we run it | Result |
| --- | --- | --- | --- | --- |
| ET-01 | Export one note | The open note's Export saves only that note, in the chosen format, named after it | `export_test.exs`, `notes_live_test.exs`; then in the browser | **Pass.** Automated tests pass for each format. In the browser *Export* in the note header opened the sheet with "Saves the open note as one file."; PDF saved `4 - Electricity bill.pdf` and nothing else. |
| ET-02 | Export ticked notes | Ticking notes shows "N selected"; Export saves only those; the ticks clear afterwards | `export_test.exs`, `notes_live_test.exs`; then in the browser | **Pass.** Automated tests pass. In the browser ticking two notes showed "2 selected" with *Export* and *Clear*; the sheet said "Saves the 2 selected notes."; Excel saved one sheet with a header row and the 2 notes; the ticks were cleared. *Changed on 22 Dec: several notes now come as a `.zip`; see ET-10.* |
| ET-03 | Export all notes | Every note the user can see; PDF and Word as one `.zip`, a file per note | `export_test.exs`, `backup_test.exs`; then in the browser | **Pass.** Automated tests pass, including unique names when two notes share a title. In the browser Word saved `notepad-notes-<time>-docx.zip` with the 4 notes. Tamil file names are marked UTF-8 in the zip, so Windows shows them correctly. |
| ET-04 | A User exports only their own notes | Other people's notes are never exported, even by a forged ID | `export_test.exs` | **Pass.** A User's "all" export holds only their notes; IDs of other people's notes, or unknown IDs, export nothing. |
| ET-05 | The files are laid out properly | PDF and Word keep the note's formatting; Excel and CSV columns line up, with typed numbers and dates | `export_test.exs` (reads the Word and Excel XML, and the PDF text); then opened in LibreOffice | **Pass.** Automated tests pass, including Tamil text read back from the PDF with `pdftotext`. The PDF is A4 with its fonts embedded. Word opened in LibreOffice with headings, lists, a table, an image and colours as in the note. Excel opened with a bold header, the body as plain text and amounts right-aligned as `₹12,34,567.50`; the tests check the frozen header, the filter, and that dates and amounts are numbers, not text. Found here and fixed: the PDF body was empty, Word left extra space in lists and table cells, and Excel showed amounts in Western grouping. |
| ET-06 | Moving between pages | The sidebar does not move or redraw | `notes_live_test.exs`, `admin_live_test.exs`; then in the browser | **Pass.** Automated tests pass, including a User refused each Admin page, both opened directly and reached from Notes. In the browser Notes → Users → Activity → Backup → Account → Notes kept the same page (no reload), and the sidebar's position and size did not change. |
| ET-07 | Verified tick | Shown beside the registered Admin only, in the sidebar, Account and Users; gone after unregistering | `registration_live_test.exs`; then in the browser | **Pass.** Automated tests pass, including another Admin with no tick and the tick going after unregistering. In the browser the tick showed in all three places. |
| ET-08 | Registration tab, registered | Two columns: details and actions on the left, *How recovery works* on the right | `registration_live_test.exs`; then in the browser | **Pass.** The left card showed the email, the Admin recovered, the business and the date, with *Change email* and *Unregister*; the right box showed the three recovery steps. Found here and fixed: since 0.4.0 the folder field in Backup and Export showed paths in capitals, and the *Type RESTORE* box showed lower-case letters as capitals. Only the recovery key box shows capitals now. |
| ET-09 | Top-bar Export with a note open | Saves only the open note, as one plain file in every format, never a `.zip`; ticked notes are left out | `notes_live_test.exs`; then in the browser | **Pass.** Automated tests pass, including an open note with another note ticked: only the open note was saved, as `<id> - Open one.csv`. In the browser, with a Tamil note open, the sheet said "Saves the open note as one file."; Excel saved `3 - மளிகை பட்டியல்.xlsx` and CSV saved `3 - மளிகை பட்டியல்.csv`, each on its own. |
| ET-10 | Top-bar Export with no note open | Every note (or the ticked ones) in one `.zip` with a file per note, in every format, Excel and CSV included | `export_test.exs`, `backup_test.exs`, `notes_live_test.exs`; then in the browser | **Pass.** Automated tests pass; each Excel and CSV file in the `.zip` has its header and one row. In the browser the sheet said "Saves every note (3)." and "A .zip file holding one Excel workbook per note."; Excel saved `notepad-notes-<time>-xlsx.zip` with 3 workbooks and PDF saved `notepad-notes-<time>-pdf.zip` with 3 PDFs. |
| ET-11 | Exporting a single note | One ticked note, or *all* when there is only one note, gives a plain file, not a `.zip` | `export_test.exs` | **Pass.** Word, Excel and CSV each saved `<id> - <title>.<ext>`, and the activity log named the note. |
| ET-12 | The sidebar photo across pages | The photo stays drawn when moving between pages; a photo that fails to load is loaded again by itself | `account_live_test.exs`; then in Chrome and in WebKitGTK | **Pass, to be confirmed in the installed app.** The automated test passes. In WebKitGTK 2.48 (the engine of the desktop window, run offscreen on Debian 12) and in Chrome, Notes → Account → Users → Activity → Notes → Account → Notes showed the photo (a 4000×3000, 1.3 MB JPEG) drawn on every page. With the photo request made to fail once, in Chrome, the photo came back by itself within 0.2 s; failing every time, Notepad stopped after 3 tries. The broken image in the client's screenshot did not happen offscreen with either the old or the new code, so it is still to be checked in the installed app. |
| ET-13 | Format tiles | One row of four tiles (two by two on a narrow window); only the chosen format is ticked | In the browser | **Pass.** At 1366×768 the four tiles sat in one row; at 390 px wide, two by two. Light and dark both checked. Found here and fixed: the tick showed on all four tiles, not only the chosen one. |
| ET-14 | No ticking in the note list | The list has no tick boxes and no selection bar; the top-bar Export saves the open note, or every note when none is open | `notes_live_test.exs`; then in the browser | **Pass.** In the browser the list showed 3 notes with no tick boxes, the rows back to their normal padding, and no selection bar; the top-bar button read "Export all notes…" with no note open and "Export the open note…" with one open, and the sheet said "Saves the open note as one file.". Automated tests pass: the list has no check boxes and no `#selection-bar`, and with another note in the list the top-bar Export on an open note saved only `<id> - Open one.csv`. |
| ET-15 | Excel and CSV laid out like the note | Details first, then the note line by line; tables as cells; numbers and dates typed; formulas guarded | `export_test.exs`, `backup_test.exs`; then the exported files read | **Pass.** Automated tests pass, including sheet names Excel accepts (`[]:*?/\` removed, at most 31 characters, never "History"), a CSV table keeping one cell per column, and `=`, `-`, `@` at the start of a cell guarded. A rich note (headings, centred text, lists, tasks, quote, code, table, picture, Tamil) exported from the browser gave a sheet named "Rent receipt" with no grid lines, labels in column A, the text rows merged across, and `fitToWidth="1"`; the CSV read as the details, a blank line, then the note with `• one`, `3. third`, `☑ done` and `Item,Cost`. Not opened in LibreOffice this time (it is not on the test machine). |
| ET-16 | Import a file Notepad exported | Comes back as it was: title, amount, formatting, pictures; logged `note_import` | `import_test.exs`; then in the browser | **Pass.** Automated tests pass for Word, Excel and PDF (title, amount, content and the picture, linked to the new note), and for a Word file edited after export, which is read as edited. In the browser the rich note's Word, Excel and PDF exports each came back with the headings, centred text, indent, nested list, tasks, quote, code and table as in the note. The PDF itself rendered on one A4 page, laid out as the note, with `notepad-note.json` attached. CSV came back with the title, the amount, the lists, the indent and the table, and the rest as plain lines, as CSV has no formatting. |
| ET-17 | Import a file from another program | Word, Excel, CSV and PDF are laid out as notes | `import_test.exs`; then in the browser | **Pass.** In the browser: a Word file became "Trip plan" with its heading, right-aligned bold text, centred italic, a bullet list, a numbered list, a 3-column table and Tamil text; an Excel workbook with two sheets became two headed tables; a semicolon CSV with a BOM became one table; a PDF printed from Chrome became "Monthly report" with its wrapped paragraph joined into one, and the Tamil text. Found here and fixed: the first heading of a Word file, or the first line of a PDF, became the title and was also left at the top of the note. Bullets drawn as shapes in a PDF come back as plain lines. |
| ET-18 | Files that cannot be imported | Refused with a reason; nothing saved or logged | `import_test.exs`, `notes_live_test.exs` | **Pass.** Refused: a `.txt` file (not offered by the file chooser), an empty file, a file whose content does not match its name (in the browser: "This is not a Word file, although its name says so."), a file over 20 MB, XML with a DOCTYPE, and a zip part that would unpack past the limit. No note, version or log entry was written. |
| ET-19 | Import sheet and activity log | One file at a time; *Import* is disabled until a file is chosen; the log shows the file | `notes_live_test.exs`, `admin_live_test.exs`; then in the browser | **Pass.** The sheet showed the drop area, the chosen file with its icon, name and size, and the four formats. After an import the new note opened with "Imported “…” as a new note.". Activity showed *Note import* with "From plan.docx" under the note's title, and the filter has *Note import*. |
| ET-20 | Account page and avatars | Left menu; ⋮ photo menu; Save pale until a change; each user without a photo a person on their own colour | `account_live_test.exs`, `admin_live_test.exs`; then in the browser | **Pass.** At 1366×800 the menu, the photo with its ⋮ menu (*Change photo*, *Remove photo*) and the two-column fields showed as in the client's picture, with *Save changes* disabled; at 600 px the menu was a row of tabs. On Users, four new users showed four different colours. Found here and fixed: the person icon was drawn at 24 px whatever the avatar's size, so in the 18 px avatars of the Activity log it spilled out of the circle. |
| RT-18 | The key email never came: the registered Admin sends a new key | Only the Admin the key recovers sees the button; it asks first; a new key is emailed; the old key is refused; `recovery_key_sent` logged; the key shown once if it cannot be emailed | `registration_test.exs`, `registration_live_test.exs`; then against the local service | **Automated tests pass**: Cancel changes nothing; another Admin, or an install that is not registered, is refused; with the service offline the key panel shows. Against the local service (22 Dec): a second "Your Notepad recovery key" email arrived, the outbox was empty, `recovery_key_sent` was logged with no details, and the new key was not in Notepad's debug log. Not yet tried in the installed app. |
| RT-19 | A key whose email failed, with no one signing in | Emailed by itself once the service answers; no call while no key is held; the key never in the log | `registration/outbox_test.exs`; then against the local service | **Automated tests pass**: with the key email refused, the try is logged without the key and the next one is set 5 minutes later; once the service answers, the next try sends the key and empties the outbox; with no key held, the service gets no call. Not yet tried against the local service or in the installed app. |
| AT-17 | The rebuilt 0.5.0 package exports | Installed, one note exports as a plain file and several as a `.zip`, also when Notepad is started without a UTF-8 locale | `scripts/build-deb.sh`; then the package installed in a Debian 13 container (`debian:trixie-slim`, `LANG` unset) and the export run as a member of `osworks-notepad` | **Pass.** One Tamil note saved `1 - மளிகை பட்டியல்.pdf` and `.xlsx` as plain files; all notes saved `notepad-notes-<time>-xlsx.zip` with 2 workbooks. Found here and fixed: with no UTF-8 locale the `.zip` failed ("could not be written (:badarg)") on the Tamil file name. The release now always treats file names as UTF-8 (`+fnu` in `rel/vm.args.eex`). |
| AT-16 | Install the 0.5.0 package; make a PDF | The PDF tool ships in the package; Tamil and Hindi print with no Indian fonts installed | `scripts/build-deb.sh`; then the package installed in a Debian 13 container (`debian:trixie-slim`), its own tool run on a Tamil and Hindi note | **Pass.** The build's glibc check passed (every binary, the PDF tool included, runs on glibc 2.36). Installed, the tool made the PDF with Noto Sans Tamil and Devanagari embedded, and `pdftotext` read back the Tamil, the Hindi and `₹12,34,567.50`. Found here and fixed: with no Tamil font on the computer, the Tamil letters were left out of the PDF. Noto Sans Tamil and Noto Sans Devanagari (about 600 KB) now ship with Notepad. The package is about 12 MB bigger, almost all of it the PDF tool. |

## Version 0.6.0: new name, uninstalling deletes the data, simpler Activity

0.6.0 (23 December 2026) answers three requests from the review of 0.5.0.

- **Name.** "OSWORKS Notepad" is now **OSNOTEPAD**, and the terminal command `osworks-notepad` is now `osnotepad`. The
  package, its folders and its group use the new name too. Installing it replaces the old package and moves the notes,
  users, backups and secret.
- **Uninstalling deletes the data.** `apt remove` now deletes every note, user, log entry and daily backup on the computer,
  as `apt purge` does. **This replaces the pass condition of AT-15 ("data kept until the documented removal step") and
  changes NFR-04.** Updating and reinstalling keep the data. Going back to 0.5.0 or earlier deletes it.
- **Activity.** The page shows when, who, what and which note. The *Details* column (titles, file names, old → new text)
  is gone from the page, so the old → new values of AT-06 are no longer shown there. The log itself still stores them, and
  still cannot be edited or deleted (FR-13).

The package tests ran in Debian 13 containers (`debian:trixie-slim`), each starting from the 0.5.0 package with one user
and one note. **Not tested:** the desktop window of 0.6.0, and the Windows and macOS installers. On Windows, try an update
from 0.5.0 (notes moved), an update of 0.6.0 (notes kept) and an uninstall (notes deleted) before releasing.

| # | Test | Pass when | How we ran it | Result |
| --- | --- | --- | --- | --- |
| UT-01 | Install over 0.5.0 | Notes and secret move across; old program, command and folders gone | `osworks-notepad` 0.5.0 with a note, then `apt install` of 0.6.0 | **Pass.** The note and the same secret were in the new folders, readable by group `osnotepad` only, and Notepad's own code read the note. `apt purge osworks-notepad` afterwards removed the old group and left the notes alone. |
| UT-02 | Install over `notepad-poc` data | As UT-01 | The data and secret put in the `notepad-poc` folders, then `apt install` | **Pass.** With folders of both old names, the newer one was moved and the other was kept, with a warning. |
| UT-03 | Install while the old app is open | Refused; nothing moved | A process running from `/usr/bin/osworks-notepad…`, then `apt install` | **Pass.** "Notepad is open…"; the note and secret were untouched. Once closed, the same command worked. |
| UT-04 | Update and reinstall | Data kept | `apt install --reinstall`; then the same package as 0.6.1 | **Pass.** The note and the same secret were there after each. |
| UT-05 | Uninstall | Program, data, secret and group gone | `apt remove osnotepad`; `apt purge` after it; `apt purge` alone | **Pass.** Nothing was left in `/var/lib/osnotepad` or `/etc/osnotepad`. Installing again started empty with a new secret. |
| UT-06 | Go back to 0.5.0 | Data deleted, as the README says | `apt install` of the 0.5.0 package over 0.6.0 | **Pass.** The old version started empty. |
| UT-07 | Activity page | When, Who, What and Note only; one row per editing session | `admin_live_test.exs`; then in the browser at 1366 and 620 px wide, light, and 1184 px, dark | **Pass.** No title, file name or note text on the page; the stored entry still holds them. |

## Version 0.6.1: OSNotepad by OSWORKS.in

0.6.1 (23 December 2026) changes the displayed name only. The app is **OSNotepad** and its maker line reads
**By OSWORKS.in**: in the window, menu, sign-in, dialogs, exported files, installers and documents. The command, package
and folders stay `osnotepad`. The company is still OSWORKS in the legal pages and support texts.

The Linux package was tested in Debian 13 containers (`debian:trixie-slim`). **Not tested:** the desktop window of 0.6.1,
and the Windows and macOS installers.

| # | Test | Pass when | How we ran it | Result |
| --- | --- | --- | --- | --- |
| NT-01 | The name in the app | "OSNotepad" and "By OSWORKS.in", each on one line; no earlier name | In the browser at 1184 and 1420 px wide, light and dark: sign-in, notes, Account → About, Activity, Privacy and the sign-out dialog | **Pass.** Nothing was cut off. Found here and fixed: the sign-in page's title showed the name twice. |
| NT-02 | Update from 0.6.0 | Note and secret kept; one menu entry, called OSNotepad | 0.6.0 with a note, then `apt install` of 0.6.1, `--reinstall`, and the same package as 0.6.2 | **Pass.** |
| NT-03 | Update from 0.5.0 | Note and secret moved; old command and folders gone | `osworks-notepad` 0.5.0 with a note, then `apt install` of 0.6.1, first with the old app open | **Pass.** Refused while it was open, with nothing moved; worked once it was closed. |
| NT-04 | Uninstall | Program, data, secret and group gone | `apt remove osnotepad`, then `apt purge`, then a new install | **Pass.** The new install started empty. |

## Version 0.7.0: own order, duplicate by dragging, the desktop's system

0.7.0 (23 December 2026) adds three things and changes the maker line to **By osworks.in**.

- **Own order.** Notes in the list are dragged up and down, or moved with `Alt+↑` and `Alt+↓`. The order is saved for
  that person only, Admin or User, like pins and stars, and the list then opens in it, as **My order**. Without one the list still opens
  newest first (FR-09). Notes cannot be moved while searching, or to another page of the list.
  While a note is dragged the others slide aside and leave a gap for it. The rest of the app stays without animations.
- **Duplicate by dragging.** A note dropped on an empty new note is copied into a new note of the user's own: title, text,
  amount and pictures. The page says *Duplicate of "…"*, and the original is not changed.
- **System.** Account → Sign-ins and the Activity page show Windows, Linux or macOS. Entries written before 0.7.0 have
  none and show "–"; they were not changed (FR-13).
- **Terms and Privacy Policy.** Both now describe the three points above, and three older statements were corrected. They
  are still drafts for legal review.

- **After the first version of 0.7.0** (DT-18 to DT-21): no line around the page while a note is held over it, "Duplicate"
  in blue, a loading bar that shows, and the registration address in the package job on GitHub.
- **Wording of the Terms and Privacy Policy** (DT-22, DT-23): both are rewritten in a professional, respectful tone for
  the customer who reads them. What they say about OSNotepad is unchanged. They are still drafts for legal review.
- **Folders and uninstalling** (24 December 2026, DT-30 to DT-36): every folder made for data is called OSNotepad
  (`osnotepad` for Linux system folders), and uninstalling also deletes OSNotepad's folder in every user's home. The Windows
  uninstall steps ran in Wine and the macOS command on a made-up folder structure in a Linux container; neither ran on a
  real Windows PC or Mac.
- **Installing and building** (24 December 2026, DT-37 to DT-40): one command installs OSNotepad on Linux without the apt
  notice, the builds on GitHub check the registration address first, and the tests wait longer for background work.
- **Uninstalling on Windows while OSNotepad is open** (24 December 2026, DT-41 to DT-45): it failed on a real laptop. The
  installer and the uninstaller now close OSNotepad themselves. The new steps ran in Wine; the test on a real Windows PC
  runs with the next build on GitHub.
- **Leaving a quote or code block, and one email per recovery key** (25 December 2026, DT-46 to DT-52): `Enter` on an empty
  last line now leaves both blocks, and a slow key email is no longer sent twice. The editor was checked in Chrome and in
  the Linux app's web engine, not in the Windows app. The registration service needs its own change for DT-52; it was
  tested in a copy, and no real email was sent.
- **Backups, saving, accounts and limits** (25 December 2026, DT-53 to DT-65): backups can have a password and no longer
  hold up others who save, restoring works on a registered computer, notes without a title are saved, and closing the window
  saves the open note first. Sign-in locks are counted for each computer login (FR-03), search ignores case in every
  language, and notes have picture limits. The page's side of closing was tested in Chrome; the real window is still to
  be tested on Linux and Windows.
- **A private data folder on Windows and macOS** (25 December 2026, DT-66 to DT-73): as on Linux, only OSNotepad and
  administrators can open the folder with the notes (NFR-06). On Windows a background service opens it; on macOS the same
  helper as on Linux. The service ran in Wine, which cannot show who may open a folder, and the macOS scripts ran in a
  Linux container. The test on a real Windows PC runs with the next build on GitHub. Nothing ran on a Mac yet.
- **One bar at the top** (26 December 2026, DT-74 to DT-81): the menu on the left is gone, so the note has more room. The
  bar holds the pages (Users, Activity and Backup for Admins only), the open page's buttons, and a menu under the person's
  name with Account and Sign out. Signing out is still on every screen (FR-04), now inside that menu. Notes, roles, backups
  and the activity log work as before. Checked in Chrome on Linux, not yet in the installed desktop window.
- **A still bar, and space above the title** (26 December 2026, DT-82 to DT-86): the first try in the desktop window showed
  the bar moving a little on every page change, and the note's title too close to the formatting bar. Both are fixed. The
  checks ran in Chrome and in WebKitGTK 2.50, the engine of the Linux window, but not yet in the installed app.

The browser tests used real mouse and keyboard events in Chrome on Linux. The package tests ran in Debian 13 containers
(`debian:trixie-slim`). **Not tested:** dragging in the installed desktop window, touch screens, and the Windows and macOS
apps. The names "Windows" and "macOS" were checked only with test data.

| # | Test | Pass when | How we ran it | Result |
| --- | --- | --- | --- | --- |
| DT-01 | Drag a note in the list | It lands in the gap the other notes leave, and stays there after a reload; other users' lists do not change | `notes_order_test.exs`, `notes_drag_test.exs`; then in the browser: to the top, to the bottom, into the middle, near the edge of a long list | **Pass.** The list scrolled at its edge, faster nearer to it. `Esc`, or a drop outside the list, put the note back. A plain click still opened the note, and the click after a drag did not. |
| DT-02 | Move a note with the keyboard | `Alt+↑` and `Alt+↓` move the focused note | In the browser | **Pass.** The focus stayed on the note. |
| DT-03 | Edits and new notes in My order | An edited note stays in its place; a new one goes on top | `notes_order_test.exs`, `notes_drag_test.exs` | **Pass.** |
| DT-04 | Drop a note on an empty new note | A saved copy with title, text, amount and pictures; the label at the top; the original unchanged | `notes_order_test.exs`, `notes_drag_test.exs`; then in the browser | **Pass.** The label stays after a reload. It says only "Duplicate" when the original is deleted or not the user's to see. |
| DT-05 | Drop a note where something could be lost | Nothing happens on a saved note, or on a new one with a title or text typed | In the browser; `notes_drag_test.exs` | **Pass.** |
| DT-06 | Move or duplicate another user's note with a forged request | Refused | `notes_order_test.exs` | **Pass.** |
| DT-07 | The system in Sign-ins and Activity | The desktop's system on new entries, "–" on old ones | `desktop_test.exs`, `account_live_test.exs`, `admin_live_test.exs`; then in the browser, light, dark and narrow | **Pass.** "Linux" on new entries. |
| DT-08 | Backups | A 0.6.1 backup restores; a new one keeps the order, the label and the system | `backup_test.exs` | **Pass.** |
| DT-09 | Update from 0.6.1 | Notes, amounts, pins, log entries and secret kept; dragging and duplicating work on them | 0.6.1 with two notes and a pin, then `apt install` of 0.7.0, `--reinstall`, and the same package as 0.7.1 | **Pass.** |
| DT-10 | Update from 0.5.0 | As NT-03 | `osworks-notepad` 0.5.0 with a note, then `apt install` of 0.7.0 | **Pass.** |
| DT-11 | Uninstall | As NT-04 | `apt remove osnotepad`, then `apt purge`, then a new install | **Pass.** The new install started empty. |
| DT-12 | All automated tests | No failures | `mix precommit` (SQLite); `mix test` on PostgreSQL 17 | **Pass.** 401 tests on each, one of them skipped on PostgreSQL. |
| DT-13 | Dragging as a User and as an Admin | Both can move and duplicate notes; each order stays with its owner | The whole browser check, signed in as a User and then as an Admin of the same notes; `notes_drag_test.exs` | **Pass.** The Admin's list stayed newest first after the User's moves, and the User's order stayed after the Admin's. |
| DT-14 | Dragging is smooth | The dragged note follows the pointer, the others slide aside, and nothing jumps at the drop | In the browser, 50 notes on the page: frame times at normal speed and with the processor slowed down 6 times | **Pass.** Half of all frames took 16.7 ms or less, and 95% took 16.8 ms or less, at both speeds (60 a second). The longest took 16.8 ms, and 50 ms when slowed down. |
| DT-15 | A slow or lost connection, or a save, during a drag | The new order shows at once; the old one returns if it cannot be saved; the drag goes on through a save | In the browser, with the connection delayed and then cut | **Pass.** |
| DT-16 | "Reduce motion" is on in the system | Dragging works, without sliding | In the browser, with the setting simulated | **Pass.** |
| DT-17 | Terms and Privacy Policy | They describe own order, duplicates and the system, and nothing the app does not do | `page_controller_test.exs`; then read in the browser, light, dark and narrow | **Pass.** Corrected: the activity log cannot be exported, its page does not show the text of changes, and accounts are switched off, not removed. |
| DT-18 | Hold a note over an empty new note | The page turns light blue, with no line around it; "Drop here to duplicate this note" is blue and never under the held note | In the browser, as a User and as an Admin, light and dark: in the middle, at the four edges and in a corner of the page | **Pass.** The text goes along under the note, and above it at the bottom of the page. It goes away at the drop; the page stays light blue until the duplicate is open. |
| DT-19 | See that a note is a duplicate | "Duplicate" is blue above the title and in the list, and easy to read | In the browser, light and dark; contrast measured, at least 4.5 to 1 | **Pass.** Between 4.97 and 6.48 to 1, also on the selected note. |
| DT-20 | A page that takes longer than 0.2 seconds | A blue bar at the top of the window until the page is there | In the browser, with the connection delayed, light, dark and after switching between them | **Pass.** Before, the bar never showed: it could not read the app's colour, and stopped with an error. |
| DT-21 | The package job on GitHub has the registration address | The job builds the `.deb`; without the address it stops and says what is missing | The build settings, without the address and with an empty one, on our computer | **Partly.** The message is right in both cases. The job itself has not run yet; it needs the repository variable `NOTEPAD_REGISTRATION_URL`. |
| DT-22 | Wording of the Terms and Privacy Policy | Polite, full sentences addressed to the customer; no blunt orders; every fact as before | `page_controller_test.exs`; each statement compared with the earlier text | **Pass.** The two pages keep their 14 sections and links. New advice, such as changing a password someone else may know, adds no promise by OSWORKS. |
| DT-23 | Read both pages in the app | Numbered sections, readable lists, nothing cut off | In the browser, light, dark and 420 px wide | **Pass.** No sideways scrolling at 1000 and 420 px. |
| DT-24 | Privacy Policy without "Transfers to other countries" | The section is gone, 13 sections in order; the encrypted connection is named under "Registration with OSWORKS" | `page_controller_test.exs` | **Pass.** To confirm: the country where the registration service is hosted. If it is outside India, the policy has to say so. |
| DT-25 | Press New note, or `Ctrl+N`, after writing a new note | An empty new note opens with the cursor in the title; the first note is saved whole, and there is one of each | `notes_live_test.exs`; then in Chrome on Windows: after the first save, straight after typing, twice in a row, and with the connection delayed | **Pass.** Before, the first note's title and text stayed on the page and could be saved again as a second note, and `Ctrl+N` straight after typing did nothing. Sorting the list straight after typing also made a second note; now the note stays open. With the cursor in the title, `Ctrl+N` and Back showed that title on the note that opened; also fixed, and checked in the Windows app window. A new note without a title still stays as it is. |
| DT-26 | Install from a private home folder without the apt notice | The commands in the README show no "Download is performed unsandboxed as root" notice | A small test package, not OSNotepad itself, in Debian 13 and 12 containers, with a home folder closed to others: the earlier command, the new ones, and `--reinstall` | **Pass.** The earlier command showed the notice on both; the new ones did not. The package was installed each time. |
| DT-27 | Back up and restore on Windows | A backup is saved, by hand and once a day; restoring it brings the notes back | `backup_test.exs`, `admin_summaries_test.exs` and `admin_live_test.exs` on Windows 11; then the development app in Chrome on it: back up to a folder, change a note, restore; the daily backup a minute after the start | **Pass.** Before, every backup on Windows failed with "You do not have permission to write to that folder", and so did restoring, which saves a copy first. Then also in the Windows app window, with a folder name in Tamil. |
| DT-28 | Start on a Windows PC without the Visual C++ runtime | The app starts; the runtime comes from its own folder | A built release on Windows 11. No PC without the runtime was at hand, so a copy of the app was changed to ask for it under names Windows does not have: before, with the files missing; after, with them in its own folder | **Partly.** Before: "erl.exe - System Error … was not found", and the app closed. After: sign-up, notes, pictures, export and import in all four formats and backup work, and the unchanged app loads the runtime from its own folder. Without the files the build stops. To confirm: the setup file itself, on a PC that has no runtime. |
| DT-29 | Paste a path with quotes ("Copy as path" in Windows File Explorer) | Backup, restore, export and Browse… take it as the same path without quotes | `admin_live_test.exs`, `notes_live_test.exs` and `path_picker_test.exs`; then in the Windows app window, with a folder name with spaces and Tamil letters | **Pass.** Before, a folder was refused with "Choose a folder first." and a file with "That file does not exist." |
| DT-30 | First start on a computer that had an earlier version | The window's folder is `~/.local/share/OSNotepad`; `in.osworks.notepad` and `in.osworks.notepad-poc` are gone; the theme is kept | The installed app on a virtual screen in a Debian 13 container; Rust tests for old, new and missing folders | **Pass.** The window opened dark, as set in the old folder. |
| DT-31 | Error log on Linux | It is made in `/var/lib/osnotepad/logs`, and every user of the computer can write to it | The installed app, opened by two users at the same time | **Pass.** Before this the log was never made: the app tried a folder it may not write to. |
| DT-32 | Update from 0.6.1, and `--reinstall` | Notes, users, secret and home folders kept; an open app is not closed | `apt install` with a user and a note; `--reinstall` with the app open for two users | **Pass.** |
| DT-33 | Uninstall on Linux with the app open for two users | The app closes; no OSNotepad data is left on the disk | `apt remove` and `apt purge`, then a search of the whole disk by name | **Pass.** After `remove`, only the package manager's own two records were left, and `purge` removed them. A saved backup, another app's folder and the targets of links in a home folder were not touched. A new install started empty. |
| DT-34 | Uninstall on Windows | The data and the OSNotepad folder of every Windows user are deleted; an update deletes nothing | The uninstall steps in a small test installer, in Wine, with two users | **Pass in Wine.** Other apps' folders and saved backups were not touched. Not tested on Windows. |
| DT-35 | `sudo osnotepad uninstall` on macOS | Asks first; deletes the app, the data and every user's folders; names what it could not delete | The command in a Linux container, with a made-up Mac folder structure and stand-ins for the Mac's own tools | **Pass there.** Without administrator rights, or with another answer than "delete", nothing was deleted. Not tested on a Mac. |
| DT-36 | Working folder of an export or import | Called `OSNotepad-export-…` with a random ending; only its owner can open it; leftovers go on uninstall | `export_test.exs`; leftovers made by hand before DT-33 to DT-35 | **Pass.** |
| DT-37 | Install on Linux with the one command | Only short, plain lines and no apt notice; the notes are kept on an update; the temporary folder is deleted | `scripts/install.sh` in Debian 12 and 13 containers, as a user with a private home folder: new install, the same version again, and updates from 0.5.0 and 0.6.1; with only `wget`, with only `curl`, and with a broken package source. The download came from a local web server | **Pass.** Plain `apt install` from the same home folder showed the notice on both. To confirm: the download from GitHub, once 0.7.0 is released. |
| DT-38 | The one command when something is wrong | A clear message, and nothing is changed | The same containers: wrong checksum, damaged or missing file, another package, an older version, no administrator rights, OSNotepad open | **Pass.** |
| DT-39 | The package job on GitHub has the registration address (DT-21) | The job checks the address first, and the `.deb` contains it | The job on GitHub with `NOTEPAD_REGISTRATION_URL` set; then the `.deb` was unpacked and searched | **Pass.** The address is in the release's settings, and the old one is nowhere in the package. The package was not installed. |
| DT-40 | Automated tests on a slow computer | A test waits for a backup, export or import to finish | The admin page tests with a wait of 1 ms, then of 5 seconds; then all tests on SQLite and PostgreSQL 17 | **Pass.** With 1 ms they failed as they had once on GitHub, where the wait was 100 ms. With 5 seconds: 407 tests on each, no failures, one skipped on PostgreSQL. |
| DT-41 | Uninstall on a real Windows laptop with OSNotepad open | OSNotepad closes and is removed | The 0.7.0 setup file of 24 December 2026, before the change below | **Fail.** The uninstaller asked "OSNotepad is running! Click OK to kill it", then stopped with "Failed to kill OSNotepad". The program and the notes stayed; the "OSNotepad Recovery" shortcut was already gone. Windows' reason for the failure is not known. |
| DT-42 | Uninstall on Windows with OSNotepad open, after the change | No question; OSNotepad closes, and everything of it is deleted | The real setup file's steps with stand-in programs, in Wine: OSNotepad not open, closing normally, not reacting, and with only its backend left; several Windows users | **Pass in Wine.** Another app's `erl.exe` kept running, and other apps' folders and saved backups were not touched. To confirm on Windows. |
| DT-43 | OSNotepad cannot be closed | A clear message with Retry and Cancel; nothing is deleted before it is closed | As DT-42, with the program file held open by another program | **Pass in Wine.** After Cancel, and without questions (`/S`), the program, notes, shortcuts and the entry in Settings → Apps were still there. Retry finished once the file was free. |
| DT-44 | Install or update on Windows with OSNotepad open | One question; OK saves, closes and goes on, Cancel changes nothing; the notes are kept | As DT-42 | **Pass in Wine.** With `/S` there is no question. To confirm on Windows. |
| DT-45 | The same on a real Windows PC, with every build | Installing, updating and uninstalling work while OSNotepad is open, and nothing is left | `scripts/test-windows-install.ps1`, in the Windows jobs on GitHub | **Not run yet.** It runs with the next Windows build. |
| DT-46 | Leave a quote | `Enter` on an empty last line goes to a normal line below; the lines typed before stay one quote | 35 editor cases with real key presses in Chrome, and with simulated ones in WebKitGTK 2.50 (the Linux app's web engine): new, saved, in the middle and last in the note, with bold, a list and a heading; undo and redo | **Pass.** Before, each `Enter` made another quote. `Backspace` in an empty quote makes it normal text. |
| DT-47 | Leave a code block | The same rule; several lines of code can be typed; `Shift+Enter` adds an empty line without leaving | The same cases | **Pass.** Before, `Enter` twice never left it on Linux, and left it too early in Chrome, whose engine the Windows app uses. On Linux, undo now also puts the cursor back where it was. Two of the 35 cases do not pass, as before this change: an empty first or last line of a code block is not kept when the note is opened again. |
| DT-48 | A quote or code block at the end of a note | There is always a line below it to click or go down to | The same cases | **Pass.** |
| DT-49 | Both blocks in the app | The note is the same after it is saved and opened again; the `/` menu says how to leave | The development app in Chrome, light and dark | **Pass.** The menu says "Enter twice to leave it". |
| DT-50 | The key email takes longer than 10 seconds | The key is shown once after 10 seconds; one email arrives, also after signing out and in again | `registration_test.exs`, `registration_live_test.exs`; then the development app with a copy of the registration service whose emails take 15 seconds | **Pass.** One email after three more sign-ins. Before, the same key was sent again. A send that fails is still tried again. |
| DT-51 | Click **Send a new key** several times quickly | One new key and one email | `registration_live_test.exs`; then as DT-50, with three clicks at once | **Pass.** The key in the email was the one on the screen. |
| DT-52 | The same key reaches the registration service twice, for example after a lost connection | The service answers as before and sends one email; after a failed email the key can be sent again | The service's own tests, in a copy with the change: 87 tests | **Pass in the copy.** To confirm: with the real service and mail server, once the change is installed there. |
| DT-53 | Restore a backup on a registered computer | The data is restored; the computer stays registered when the same Admin is in the backup, and otherwise says to register again | `backup_test.exs`, `admin_live_test.exs`; then the development app in Chrome | **Pass.** Before, the restore stopped with an error and changed nothing. |
| DT-54 | Write a note without a title, or clear the title of a note | A new note is saved as "Untitled note", an existing one keeps its last title; an empty new note is not saved | `notes_live_test.exs`; then real key presses in Chrome | **Pass.** |
| DT-55 | Close the window right after typing | The text is saved first; if it cannot be saved, OSNotepad asks | The page's answers in Chrome: saved note, new note without a title, and a note someone else changed; unit tests of how the window reads the answers | **Pass there.** To confirm: with the real window on Linux and Windows. If the page does not answer for 5 seconds, the window closes. |
| DT-56 | Save a backup with a password, and restore it | Nothing in the file can be read; restoring asks for the password; a wrong password and a changed or shortened file are refused | `crypt_test.exs`, `backup_test.exs`, `admin_live_test.exs`; then in Chrome, light and dark | **Pass.** Without a password there is a warning first. Backups from 0.1.0 and 0.6.1 are still restored. |
| DT-57 | Make a backup while others are saving | Nobody waits; little memory is used | A database with 125 pictures (500 MB); another program saved 20 times a second during the backup | **Pass.** 231 saves, none failed, the slowest took 7 ms. Memory stayed below 270 MB for the backup and the restore. On the development PC the backup took 26 seconds and the restore 52. |
| DT-58 | The daily backup is cut off, for example by a power cut | It does not count as done; the next check makes a complete one | The program was killed in the middle of the daily backup, then run again | **Pass.** What was left of the cut-off file is deleted after an hour. |
| DT-59 | Import files in other text encodings, and very large ones; export a note with a long Tamil title | Each file is imported or refused with a clear message; the export is saved | `import_test.exs`, `xml_test.exs`, `zip_test.exs`, `export_test.exs` | **Pass.** Before, a long Tamil title could not be exported. |
| DT-60 | Change your password | You are signed out everywhere else and stay signed in here; after 5 wrong current passwords that form waits 5 minutes | `accounts_test.exs`, `account_live_test.exs` | **Pass.** |
| DT-61 | Five wrong passwords from one computer login | Sign-in with that username waits 5 minutes for that login only; an Admin's password reset ends the wait | `accounts_test.exs` | **Pass.** AT-07 is unchanged for one person at one computer login. |
| DT-62 | An Admin who was just switched off, with the Users page still open, switches off the last other Admin | Refused: one Admin always stays active | `accounts_test.exs` | **Pass.** The check now runs together with the change. Not tested with two clicks at exactly the same moment. |
| DT-63 | Search with capital and small letters in other languages | Notes are found either way, on SQLite and PostgreSQL | `notes_test.exs`; the update of a filled database in `repo_migrate_test.exs` | **Pass on SQLite.** To confirm on PostgreSQL: the checks on GitHub. |
| DT-64 | Edit a long note many times | The log keeps the old and new text of the part that changed, not the whole note each time (FR-12); earlier entries stay as they are (FR-13) | `change_test.exs`, `notes_test.exs` | **Pass.** |
| DT-65 | Add more pictures than the limit | A clear message, and nothing is lost: 100 pictures and 100 MB for a note, 2 GB for all notes | `pictures_test.exs`, `import_test.exs` | **Pass.** Notes already over a limit keep their pictures. Pictures you removed count too while older versions of the note use them. |
| DT-66 | Install on Windows, then open the data folder as another Windows user | Only OSNotepad's service, Windows and administrators can list, read or change the folder and the secret | The service's own tests and `osnotepad-service install` in Wine; `scripts/test-windows-install.ps1` with a second Windows user, in the Windows jobs on GitHub | **To confirm on GitHub.** In Wine the service was installed, started, stopped and removed, and its 7 tests passed; Wine has no way to delete the service account's profile folder, the last step of removing. Wine does not keep Windows' folder rules, so who may open the folder is not shown there. |
| DT-67 | Use OSNotepad as that second Windows user | The app opens, and a backup can be saved in a folder of that user and restored from it; the file belongs to that user | `scripts/test-window.mjs` with the real channel between window and backend, on Linux; the same script in `scripts/test-windows-install.ps1` | **Pass on Linux. To confirm on GitHub.** All 6 steps of the script passed, with the files going through the handover folder as on Windows. |
| DT-68 | Save an export or a backup, or restore one, when the backend cannot open the person's folder | The window copies the file with the person's own rights; an existing file is not replaced, and a problem gives a clear message | `user_files_test.exs`; Rust tests of the window | **Pass.** On Linux and macOS the backend still writes the file itself. |
| DT-69 | Update a Windows PC or a Mac on which others could open the folder | The folder is closed and gets a new secret; notes, users and backups are kept; everyone signs in once more | `scripts/test-windows-install.ps1`; `postinstall` in a Debian container with stand-ins for the commands only a Mac has | **Pass in the container. To confirm on GitHub and on a Mac.** |
| DT-70 | Update again, once the folder is closed | The secret and the notes stay as they are, and people stay signed in | As for DT-69; the comparison of folder rules in the service's tests | **Pass in the container. To confirm on GitHub.** Not shown in Wine, for the reason in DT-66. |
| DT-71 | The macOS installer is cut off halfway while it closes the folder | The folder stays closed to people, and the next install finishes the work | `postinstall` in the same container, stopped halfway and run again | **Pass in the container. To confirm on a Mac.** |
| DT-72 | Close the window, end it, or uninstall while windows of two Windows users are open | The service stops the backend of a window that is gone; uninstalling removes the service and all data, and keeps backups saved elsewhere | `scripts/test-windows-install.ps1` | **Not run yet.** It runs with the next Windows build. |
| DT-73 | Start OSNotepad on a Mac as two different users | Both can use it, neither can open the data folder, and each one's folder field starts in their own home folder | By hand, on a Mac | **Not run yet.** The helper is type-checked for macOS, and its tests pass on Linux. |
| DT-74 | Sign in as a User, then as an Admin | A User sees only **My notes**. An Admin sees **Notes**, **Users**, **Activity** and **Backup**, and only the open page is marked | `top_bar_test.exs`; then in the browser | **Pass.** The backend still refuses the Admin pages to a User, as before. |
| DT-75 | Open the menu under your name on every page | It holds Account and Sign out (FR-04). A click outside or `Esc` closes it, and the keyboard goes back to the name | `top_bar_test.exs`; then in the browser, with the mouse and with the keyboard only | **Pass.** |
| DT-76 | Choose Sign out, then Cancel, `Esc` or Yes | It asks first. Cancel and `Esc` change nothing; Yes signs out, and the notes ask for a sign-in again | In the browser: opened with the mouse and with the keyboard | **Pass.** The keyboard starts on Cancel. |
| DT-77 | Look at every page in windows from 720 to 1420 wide | Nothing is cut off, covered or overlapping, and nothing scrolls sideways | In the browser: 15 widths, light and dark, Admin and User, a long name with the Verified tick, and the registration reminder shown and hidden; 360 page views | **Pass.** |
| DT-78 | Make the window narrow | Below 1000, Import and Export are in a **More** menu. Below 870, the open note covers the list, and closing it brings the list back | `top_bar_test.exs`; then in the browser | **Pass.** At 720 the tabs, New note, More and the account picture still fit, for an Admin too. |
| DT-79 | Use `Ctrl+K`, `Ctrl+N` and `Esc` with the new bar | They work as before. In a narrow window `Ctrl+K` closes the open note first, because the search box is behind it | In the browser, 720 and 1180 wide | **Pass.** While a menu is open, the shortcuts wait. |
| DT-80 | Type in a note and choose another page at once | The text is saved first and is there when the note is opened again | In the browser: to another tab, and to Account | **Pass.** |
| DT-81 | Open the app with no note open | The empty page shows a short text and the key hints. **New note** is only in the bar | `top_bar_test.exs`; then in the browser | **Pass.** |
| DT-82 | Open a new note and a saved note | The title has clear space above it: 40px, and 28px in a window below 870 wide. It is at the same place in both | In Chrome and WebKitGTK, 720 and 1180 wide | **Pass.** |
| DT-83 | Go from page to page and from note to note | The logo, the tabs, the account button and the title stay at exactly the same place; only the open page's own buttons change | In Chrome and WebKitGTK, every frame measured: Admin and User, 720 to 1920 wide, light and dark, and the tabs on Account | **Pass.** The open tab was in bolder letters, so the tabs beside it moved by 1 to 3px. It now has the same letters, and its colour shows that it is open. |
| DT-84 | Watch your photo in the bar while you change pages | It never disappears | As for DT-83; also with fast changes, a photo that loads only at the second try, a new photo, and a removed one | **Pass.** In WebKitGTK it was gone for about 0.05 to 0.1 seconds after each change. With the fix switched off, the check finds this again. |
| DT-85 | Open Account, Backup or a note for the first time after the start | The letters do not change their shape or place | As for DT-83 | **Pass.** Two fonts were loaded only when first needed; they are now loaded at the start. |
| DT-86 | Go to another program and come back | Nothing moves | In WebKitGTK: the window left and entered again, and hidden and shown | **Pass.** Unsaved text is saved, so its save status and its line in the list change. |
| DT-87 | Build the installers and look at the file names | All in small letters, the same as the package: `osnotepad_0.7.0_amd64.deb`, `osnotepad_0.7.0_x64-setup.exe`, `osnotepad_0.7.0_aarch64.pkg` and `osnotepad_0.7.0_x64.pkg`. The app is still shown as OSNotepad | A real .deb build on Debian 12. Windows and macOS: the scripts read only | **Pass** on Linux: the file has the new name, and the package inside is `osnotepad` 0.7.0. **Not run** on Windows and macOS; the next build on GitHub shows it. |
| DT-88 | Open Notes as an Admin, on an install registered with a verified email | The registered Admin's name has the blue tick in the list, under the title of the open note, after "by …", and in Details → Info. Nobody else's name has it. Without a registration there is no tick | Automatic tests; also in Chrome and WebKitGTK, 720 to 1920 wide, light and dark, with a very long name | **Pass.** A long name is cut with "…" and the tick stays visible. History shows names without a tick: it keeps only the name as text. |
| DT-89 | In the list, click the tick, then drag a note by its tick | The click opens the note. The note moves, and its order is kept | A real mouse click and drag in Chrome; the click also in WebKitGTK | **Pass.** |
