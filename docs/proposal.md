# OSNotepad: Proposal

> **OSNotepad** by osworks.in was called "Notepad" until version 0.6.1. The SRS uses the earlier name.

**From:** OSWORKS
**For:** the Notepad SRS of 14 December 2026
**Status:** DRAFT for discussion. Sections marked [TBD] still need our input.

---

## 1. What we will deliver

We will build OSNotepad as described in the SRS. It is a multi-user notepad desktop app for aBCOS (Debian 13, Xfce, amd64), built with Elixir, Phoenix LiveView and SQLite. It is packaged as one `.deb` file and launched from the Xfce menu.

OSNotepad answers the five questions in the SRS. Each answer is backed by the acceptance tests AT-01 to AT-15 and by measurements on a 4 GB PC:

| SRS question | How OSNotepad answers it |
|---|---|
| Can it be installed as a `.deb` and launched from the menu? | One `.deb` file that bundles its own Erlang runtime; installs with `apt install`, with no internet needed (AT-01) |
| Does it run well on a 4 GB PC? | Cold start, memory and 10,000-note list and search are measured on a 4 GB, 2-core Debian 13 Xfce machine (NFR-05, AT-13) |
| Are permissions enforced by the backend for several users on one PC? | Every read and write goes through one permission module in the backend; forged requests are refused and logged (FR-07, FR-08, AT-04) |
| Does the same code run on SQLite and PostgreSQL? | One codebase; the database is chosen by configuration. The full automated test suite runs on both in GitHub Actions (NFR-13, NFR-15, AT-14) |
| Can a non-technical user back up and restore safely? | One-click backup to a folder or USB drive, a daily automatic backup (last 7 kept), and a checked restore that saves a copy of the current data first (FR-15 to FR-17) |

Deliverables: the source repository, the `.deb` and its build script, a README (build, install, uninstall, backup and restore, licences), CI on both databases, a 2–4 page findings report, a demo, and the AT-01 to AT-15 results.

## 2. Desktop shell: Tauri + ElixirKit

NFR-12 asks us to evaluate Elixir Desktop against Tauri + ElixirKit. We propose to **build with Tauri + ElixirKit**. The findings report will compare the two.

| | Tauri v2 + ElixirKit | Elixir Desktop |
|---|---|---|
| Window | The system WebKitGTK webview (already used by Xfce apps) | wxWidgets plus a webview, via Erlang's `wx` |
| Size and memory | Small native shell; the app's memory is mostly the Erlang VM | Needs Erlang's wx libraries and their dependencies |
| Packaging | Tauri produces `.deb` files directly; installs and removes cleanly | `.deb` packaging is not built in, so we would have to write it |
| Native dialogs (choosing a USB folder) | Built in (tauri-plugin-dialog) | Possible through wx |
| Path to Windows and macOS | The same shell builds for both | Also possible, with more effort per platform |
| Maturity | Tauri is widely used. ElixirKit is new (v0.1, from the Livebook team), and we will report any problems we find with it | Older and used in production by a few apps |

How it fits together:

```
Xfce menu → OSNotepad (Tauri window, runs as the signed-in OS user)
   └─ starts the Elixir backend (Phoenix on 127.0.0.1, random port)
         └─ SQLite database in /var/lib/osnotepad/
   └─ opens its window on the backend with a one-time launch key
```

## 3. Security and data design

- **Passwords:** stored as bcrypt hashes (FR-02). No default users or passwords exist. The first Admin is created on first launch (FR-01, NFR-09).
- **Sign-in protection:** after 5 wrong passwords the username is locked for 5 minutes (FR-03). Users are signed out after 15 minutes idle, and a sign-out button is on every screen (FR-04).
- **Database is private to the app (NFR-06):** the database folder belongs to a dedicated `osnotepad` group, and other OS users cannot read it. The app reaches it through a small helper program that runs with that group. Other OS users can still *use* the app, but cannot copy the database file.
- **Local only (NFR-08):** the backend listens on 127.0.0.1 only and accepts only its own window. It does this with a single-use launch key and an origin and host check. A browser pointed at the port gets "403 Forbidden".
- **Secrets:** generated on the PC at install time and never shipped in the package (NFR-09).
- **Money:** stored as whole paise (integers), so ₹0.10 + ₹0.20 is exactly ₹0.30 (FR-11).
- **Audit:** every note change is saved together with its log entry in one transaction, and the log records old and new values. The app offers no way to change or delete log entries (FR-12 to FR-14).
- **Crash safety:** SQLite runs in WAL mode with full sync, and we test it by killing the app and powering off the PC mid-save (NFR-07, AT-10).
- **No telemetry; the network only for optional registration** (NFR-02, NFR-10, as changed by the change request of 19 Dec 2026). OSNotepad connects to the internet only when an Admin registers, verifies or changes the email, unregisters, or when a recovery key is emailed. Notes, users and passwords are never sent. Without registering, OSNotepad makes no network connections.

## 4. Points we would like you to confirm

1. **WebKitGTK on aBCOS (affects AT-01).** The `.deb` needs `libwebkit2gtk-4.1-0` from Debian 13. If the aBCOS image does not already include it, an offline install will stop on that missing package. Options: (a) add it to the aBCOS base image, (b) we ship an offline bundle containing it, or (c) AT-01 is run with access to a Debian mirror. Which do you prefer?
2. **Limits of "browser access" protection (NFR-08).** The guard stops browsers and other programs from using the app's port. It cannot stop someone who already controls the same OS account, because that person can control the app window too. The app's own sign-in remains the real access control. Is this acceptable?
3. **Backup format.** A backup is one checked file (`.npbak`) holding all the data, not a raw copy of the database file. It is checksummed, can be restored on SQLite or PostgreSQL, and is never a half-written copy. Please confirm this suits you.
4. **Search.** Search matches words in the title and body, ignoring case for English letters. Full-text indexing (SQLite FTS5) works on SQLite only, so we left it out to keep both databases on the same code. We will report search speed at 10,000 notes.
5. **"Total of the amounts listed" (FR-09).** We show both the total for the current page and the total for all notes that match the search. Please tell us if you want only one of them.
6. **Amounts.** We do not allow negative amounts, and we cap an amount at 11 digits of rupees. Please tell us if refunds or credits need negative amounts.
7. **Elixir version.** ElixirKit requires Elixir 1.19 or later. This meets NFR-11 (1.16 or later), but it is newer than the Elixir that Debian 13 packages. The `.deb` bundles its own runtime, so nothing extra is installed on the PC.

## 5. Plan and timeline

| Step | Content | Duration |
|---|---|---|
| M0 | This proposal, project skeleton, CI on both databases | [TBD] |
| M1 | Sign-in, first-run setup, lockout, idle sign-out, user management | [TBD] |
| M2 | Notes, amounts, search, paging, totals, activity log | [TBD] |
| M3 | Backup, restore, daily backup, CSV export | [TBD] |
| M4 | Desktop window (Tauri + ElixirKit), helper, native folder picker | [TBD] |
| M5 | `.deb` build on Debian 13, install, uninstall and purge scripts, menu entry | [TBD] |
| M6 | AT-01 to AT-15 on a 4 GB Debian 13 Xfce machine, measurements, findings report, demo | [TBD] |

## 6. Team, cost and what we need from you

- **Team:** [TBD]
- **Cost:** [TBD]
- **From you:**
  - the GitHub repository (or our repository to hand over);
  - the aBCOS ISO or image, or confirmation that stock Debian 13 Xfce is close enough for testing;
  - answers to section 4;
  - a demo date.

## 7. Licences

Phoenix, LiveView, Ecto, `ecto_sqlite3`, `bcrypt_elixir`, Tauri and ElixirKit, and almost all of their dependencies, have permissive licences (MIT, Apache-2.0, BSD, ISC). The README lists every package and its licence (NFR-16), generated from the build itself.

One exception: Tauri itself depends on five small Rust libraries under the Mozilla Public License 2.0 (`selectors`, `cssparser`, `cssparser-macros`, `dtoa-short`, `option-ext`). MPL-2.0 applies file by file: we use these libraries unchanged, so the only duty is to tell users where their source code is, which the README does. Every Tauri app has them. Please confirm this is acceptable under NFR-16.

The window uses the system's WebKitGTK and GTK libraries (LGPL). They come from Debian and are not shipped in our package.
