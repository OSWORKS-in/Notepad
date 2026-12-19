## Download

Choose the file for your computer under **Assets** below.

| Computer | File |
| --- | --- |
| Debian 12/13, Ubuntu (64-bit PC) | `OSWORKS-Notepad_{{VERSION}}_amd64.deb` |
| Windows 10/11 (64-bit) | `OSWORKS-Notepad_{{VERSION}}_x64-setup.exe` |
| Mac with Apple Silicon (M1 or later) | `OSWORKS-Notepad_{{VERSION}}_aarch64.pkg` |
| Mac with an Intel chip | `OSWORKS-Notepad_{{VERSION}}_x64.pkg` |

### Linux

```sh
sudo apt install ~/Downloads/OSWORKS-Notepad_{{VERSION}}_amd64.deb
```

Open **Notepad** from the applications menu, or run `osworks-notepad` in a terminal. To update later, close Notepad and install the newer `.deb` the same way. Notes, users, history and backups are kept.

### Windows

Run `OSWORKS-Notepad_{{VERSION}}_x64-setup.exe`. The installer is not yet code-signed, so Windows may show **"Windows protected your PC"**: choose **More info → Run anyway**.

### macOS

Open the `.pkg` file. The package is not yet signed with an Apple Developer ID, so the first time macOS says it cannot verify it: open **System Settings → Privacy & Security**, choose **Open Anyway**, then open the `.pkg` again.

### Check the download (optional)

Every file has a `.sha256` file next to it. Download both into the same folder, then:

```sh
sha256sum -c OSWORKS-Notepad_{{VERSION}}_amd64.deb.sha256               # Linux
shasum -a 256 -c OSWORKS-Notepad_{{VERSION}}_aarch64.pkg.sha256     # macOS
```

On Windows, run `Get-FileHash .\OSWORKS-Notepad_{{VERSION}}_x64-setup.exe` in PowerShell and compare it with the `.sha256` file.
