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
| AT-13 | Load 10,000 notes | List opens and search returns within targets | `Notepad.LoadTest.run(10_000)`, then timed in the window | pending |
| AT-14 | Run the test suite against PostgreSQL | All tests pass with configuration changes only | `NOTEPAD_DB=postgres mix test`, locally and in CI | **Pass locally:** `NOTEPAD_DB=postgres mix test`: 3 doctests, 126 tests, 0 failures (SQLite: the same). CI: pending the first push. |
| AT-15 | Uninstall | App removed; data kept until the documented removal step | `apt remove`, check data; then `apt purge` | pending |

## Measurements (NFR-05)

| What | Target | Result |
| --- | --- | --- |
| Cold start, menu click to sign-in screen | < 10 s | pending |
| RAM, shell + backend + webview, 10,000 notes | < 400 MB | pending |
| Install size | — | pending |
| List of 10,000 notes, first page | < 2 s | pending |
| Search across 10,000 notes | — | pending |
