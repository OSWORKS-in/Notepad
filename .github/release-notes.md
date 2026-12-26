## Download

Choose the file for your computer under **Assets** below.

| Computer | File |
| --- | --- |
| Debian 12/13, Ubuntu (64-bit PC) | `OSNotepad_{{VERSION}}_amd64.deb` |
| Windows 10/11 (64-bit) | `OSNotepad_{{VERSION}}_x64-setup.exe` |
| Mac with Apple Silicon (M1 or later) | `OSNotepad_{{VERSION}}_aarch64.pkg` |
| Mac with an Intel chip | `OSNotepad_{{VERSION}}_x64.pkg` |

### Linux

Open a terminal and run this command. It downloads OSNotepad, checks the download and installs it:

```sh
wget -qO- https://github.com/OSWORKS-in/Notepad/releases/download/v{{VERSION}}/install.sh | bash
```

If nothing appears, the computer could not reach GitHub: check the internet connection and run it again.

Or download the `.deb` below and install it yourself:

```sh
install -m 644 ~/Downloads/OSNotepad_{{VERSION}}_amd64.deb /tmp/
sudo apt install /tmp/OSNotepad_{{VERSION}}_amd64.deb
```

The first line puts the file where apt can read it.

Open **OSNotepad** from the applications menu, or run `osnotepad` in a terminal. To update later, close OSNotepad and install the newer version the same way. Notes, users, history and backups are kept.

Versions up to 0.5.0 were called "OSWORKS Notepad" (`osworks-notepad`). Installing this one replaces them and moves the notes across.

**Uninstalling (`sudo apt remove osnotepad`) also deletes the notes, users and backups on that computer**, and OSNotepad's folder in every user's home. Save a backup to a USB drive first if you want to keep them.

### Windows

Run `OSNotepad_{{VERSION}}_x64-setup.exe`. The installer is not yet code-signed, so Windows may show **"Windows protected your PC"**: choose **More info → Run anyway**.

To update later, run the newer setup file. If OSNotepad is open, it asks once, then saves and closes it. Notes, users and backups are kept.

From version 0.7.0, only OSNotepad and the PC's administrators can open the folder with the notes. When you update from an earlier version, everyone signs in once more.

Uninstalling in **Settings → Apps** closes OSNotepad and also deletes the notes, users and backups on that PC.

### macOS

Open the `.pkg` file. The package is not yet signed with an Apple Developer ID, so the first time macOS says it cannot verify it: open **System Settings → Privacy & Security**, choose **Open Anyway**, then open the `.pkg` again.

To update later, close OSNotepad for every user of the Mac, then open the newer `.pkg`. Notes, users and backups are kept. From version 0.7.0, only OSNotepad and the Mac's administrators can open the folder with the notes. When you update from an earlier version, everyone signs in once more.

To uninstall, run `sudo osnotepad uninstall` in Terminal. It asks first, then deletes the app with the notes, users and backups on that Mac. Dragging the app to the Bin leaves the data.

### New layout

From version 0.7.0 there is one bar at the top instead of the menu on the left, so your notes have more room. **Account** and **Sign out** are in the menu under your name. Admins find **Users**, **Activity** and **Backup** beside **Notes**. In a small window, Import and Export are in the **More** (`⋯`) menu.

### Backups

An Admin can give a backup a password when saving it (**Backup** page). Keep the password safe: if it is forgotten, nobody can open that backup. Backups from every earlier version can be restored. A backup with a password can only be opened by version 0.7.0 or later.

### Check the download (optional)

Every file has a `.sha256` file next to it. Download both into the same folder, then:

```sh
sha256sum -c OSNotepad_{{VERSION}}_amd64.deb.sha256               # Linux
shasum -a 256 -c OSNotepad_{{VERSION}}_aarch64.pkg.sha256     # macOS
```

On Windows, run `Get-FileHash .\OSNotepad_{{VERSION}}_x64-setup.exe` in PowerShell and compare it with the `.sha256` file.
