# OSNotepad on macOS

OSNotepad's main target is aBCOS (Debian 13 with Xfce), shipped as a `.deb`. The same app is also built as a macOS
installer package, `OSNotepad_<version>_<chip>.pkg`, where `<chip>` is `aarch64` for Apple Silicon Macs (M1
and later) or `x64` for Intel Macs. This page explains how to build it, how to install it, where it keeps its data,
and how it differs from the Linux package.

## 1. Build the installer

There are two ways to build it. Both give the same file.

### On GitHub (no Mac needed)

1. Push the branch to GitHub.
2. Open the repository's **Actions** tab and choose **macOS build** on the left.
3. Click **Run workflow**, pick the branch and the chip (**apple-silicon** or **intel**), and click **Run workflow**
   again.
4. When the run finishes (about 15–30 minutes the first time, less after that), open it and download
   **notepad-macos-apple-silicon** (or **notepad-macos-intel**) under *Artifacts*. It is a zip that holds the `.pkg`.

The workflow (`.github/workflows/macos.yml`) only runs when started this way. It runs the same script as below on a
GitHub-hosted Mac (macOS 15). Its Erlang/OTP comes from `erlef/otp_builds`, which links OpenSSL into the VM, so the app
does not need Homebrew or anything else on the Mac it is installed on.

macOS minutes on GitHub are free for public repositories; for private ones they count about ten times Linux minutes.

### On a Mac

Install these once:

| Tool | Version | Where |
|---|---|---|
| Xcode Command Line Tools | any recent | `xcode-select --install` |
| Erlang/OTP | 27 | for example `brew install erlang@27`, or mise / asdf |
| Elixir | 1.19, built for OTP 27 | <https://elixir-lang.org/install.html#macos> |
| Rust | stable | <https://rustup.rs> |
| Tauri CLI | 2.x | `cargo install tauri-cli --version "^2" --locked` |

Then, in Terminal, from the project folder:

```sh
scripts/build-macos.sh          # → dist/OSNotepad_0.6.1_aarch64.pkg
```

The script (`scripts/build-macos.sh`):

1. checks every tool above and says what to install if one is missing;
2. removes the previous build's assets and release, then fetches the Elixir dependencies (`MIX_ENV=prod`, SQLite);
3. runs `cargo tauri build --bundles app`. Tauri first builds the Elixir release (`src-tauri/tauri.macos.conf.json`),
   whose native files (the Erlang VM, the password hashing and SQLite libraries) are signed by the release step in
   `mix.exs`; then it builds the window and signs the app;
4. wraps `OSNotepad.app` in an installer package with `pkgbuild`, with the script that creates the data folder
   (`packaging/macos/scripts/postinstall`);
5. copies the package to `dist/` and prints its path and size.

It stops at the first step that fails. Add `--skip-clean` to keep the previous build's files for a faster rebuild.

**One caution if you build on your own Mac:** an Erlang/OTP from Homebrew, mise or asdf links to Homebrew's OpenSSL.
A package built with it runs on Macs that have the same Homebrew OpenSSL, but not on others. For packages that you
give to other people, build on GitHub, or install Erlang/OTP from <https://github.com/erlef/otp_builds>.

## 2. Install

1. Double-click `OSNotepad_<version>_<chip>.pkg`.
2. macOS refuses to open it the first time, because the package is not signed with an Apple Developer ID (see
   section 5). Open **System Settings → Privacy & Security**, scroll down to the message about the package, and click
   **Open Anyway**. Confirm, then follow the installer. It asks once for an administrator's password, because OSNotepad
   is installed for every user of the Mac.
3. Start **OSNotepad** from Launchpad or the Applications folder. The first person to open it creates the Admin
   account, exactly as on Linux.

**Updating.** Close OSNotepad and open the newer `.pkg`. The notes, users and backups are kept.

**From 0.5.0 or earlier.** Those versions were called "OSWORKS Notepad". The installer moves their data to
`/Library/Application Support/OSNotepad`, then removes the old app and its `osworks-notepad` command. It stops if the old
app is open.

**To uninstall it,** run this in Terminal. It deletes the app **and every user's notes, accounts, activity log and daily
backups**, and OSNotepad's folders in each user's Library. It cannot be undone, so it asks first; save a backup somewhere
else, such as a USB drive, to keep anything:

```sh
sudo osnotepad uninstall
```

macOS has no uninstaller of its own, and dragging the app to the Bin leaves the data on the Mac. If that was already done,
the command above still works. If macOS does not let the command delete a folder in another person's Library, it names the
folder.

## 3. Where the data is

| What | Where |
|---|---|
| Notes database, images, daily backups | `/Library/Application Support/OSNotepad` (shared by every user of the Mac) |
| The app's secret (`secret_key_base`) | `/Library/Application Support/OSNotepad/secret_key_base`, made by the installer |
| Error log (one per macOS user) | `~/Library/Logs/OSNotepad/notepad.log` |
| The window's own data: theme, remembered sign-in name, cache (one per macOS user) | `in.osworks.osnotepad` in the WebKit, Caches and HTTPStorages folders of `~/Library`. macOS names these after the app's identifier (`in.osworks.notepad` in earlier versions; the first start moves them) |
| Working files during an export or import | `OSNotepad-export-…` in the user's temporary folder, deleted right after it |
| The program | `/Applications/OSNotepad.app` |

The installer creates the data folder for the `staff` group, which every person who signs in to a Mac belongs to,
and makes the secret once (64 random bytes). Every user can read the secret, but only administrators can change it.
Other accounts (guests, sharing-only users) get no access. As on Linux, an administrator can point the app elsewhere
with the `NOTEPAD_DATA_DIR`, `NOTEPAD_SECRET_FILE` and `NOTEPAD_LOG_DIR` environment variables.

**Backups and CSV export:** drives mounted under `/Volumes` (USB sticks, SD cards, other disks) are offered with one
click, and the folder field starts in the user's own folder (`/Users/<name>`).

To start again from nothing (for a test), uninstall it as in section 2, and install again.

## 4. How macOS differs from the Linux package

| | Linux (`.deb`) | macOS (`.pkg`) |
|---|---|---|
| Who can open the database file | Only the backend, through the `osnotepad` group (setgid helper `osnotepad-backend`) | Every person who signs in to the Mac (group `staff`) |
| Starting the backend | Through the setgid helper | The window starts the bundled release (`Contents/Resources/rel/bin/notepad`) directly |
| Rights needed to install | `sudo apt install` | Administrator, once |

**Known limit.** The macOS build does not use the setgid helper, so the data folder is shared with every person who
signs in to the Mac, as on Windows. OSNotepad's own sign-in, roles and Activity log still apply inside the app, but a
macOS user who opens `/Library/Application Support/OSNotepad` in the Finder could copy the database file itself.
The Linux package does not have this limit (NFR-06). To close this gap, a later version could run the backend as a
macOS launch daemon under its own account, and give only that account the data folder.

## 5. Signing

The app and the Elixir release are signed **ad hoc** (no Apple account), which Apple Silicon Macs need before they
run any program. Because there is no Developer ID, macOS asks the user to allow the package once (section 2).

To remove that step, OSWORKS needs an Apple Developer Program membership (99 USD a year). Then:

1. Make a **Developer ID Application** certificate and an app-specific password for the Apple ID.
2. Set `APPLE_SIGNING_IDENTITY` (and, for notarization, `APPLE_ID`, `APPLE_PASSWORD`, `APPLE_TEAM_ID`) when running the
   build. The release step in `mix.exs` and Tauri both pick these up, so the VM, the NIFs and the app are signed with
   the Developer ID and the hardened runtime (`src-tauri/App.entitlements`), and Tauri notarizes the app.
3. Sign the package too, with a **Developer ID Installer** certificate (`pkgbuild --sign "Developer ID Installer: …"`),
   and notarize it with `xcrun notarytool submit … --wait` and `xcrun stapler staple`.

On GitHub, the certificate and passwords go into repository secrets. This is not set up yet.

## 6. Status

The macOS build is new in this round and has not been run on a Mac yet. The Elixir code paths for macOS (volumes,
data and log folders) have unit tests, and the Rust code compiles for Linux and Windows with the macOS changes in
place. The full package is proven only by running the GitHub workflow, or the script on a Mac, and then installing it.
The acceptance tests in `docs/acceptance-tests.md` were run on Debian, not on macOS.
