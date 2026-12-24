//! The folder of the window's own data in each OS user's home: the theme, the
//! remembered sign-in name and the web view's cache. It holds no notes.
//!
//! It is called OSNotepad: `~/.local/share/OSNotepad` on Linux and
//! `%LOCALAPPDATA%\OSNotepad` on Windows, next to the error log. macOS does not
//! let an app choose: it names these folders in `~/Library` after the app's
//! identifier, `in.osworks.osnotepad`.
//!
//! Earlier versions named it after their identifiers, `in.osworks.notepad` and,
//! before that, `in.osworks.notepad-poc`. `take_over` moves what is in those to
//! the new folder and deletes them. Uninstalling deletes the new and the old ones
//! (packaging/postrm, packaging/windows/hooks.nsh, packaging/osnotepad).

use std::io;
use std::path::{Path, PathBuf};

use tauri::{AppHandle, Manager};

#[cfg(not(target_os = "macos"))]
const NAME: &str = "OSNotepad";

/// Names of earlier versions, newest first.
const OLD_NAMES: [&str; 2] = ["in.osworks.notepad", "in.osworks.notepad-poc"];

/// The window's data folder, with the data of earlier versions moved into it.
/// `None` leaves the choice to the web view.
#[cfg(not(target_os = "macos"))]
pub fn window_data(app: &AppHandle) -> Option<PathBuf> {
    let base = app.path().local_data_dir().ok()?;
    let new = base.join(NAME);
    for old in OLD_NAMES {
        report(&base.join(old), take_over(&base.join(old), &new));
    }
    Some(new)
}

/// macOS: only moves the data of earlier versions to the folders macOS now
/// uses.
#[cfg(target_os = "macos")]
pub fn window_data(app: &AppHandle) -> Option<PathBuf> {
    let library = app.path().home_dir().ok()?.join("Library");
    let name = &app.config().identifier;
    for (folder, suffix) in [
        ("WebKit", ""),
        ("Caches", ""),
        ("HTTPStorages", ""),
        ("HTTPStorages", ".binarycookies"),
        ("Cookies", ".binarycookies"),
    ] {
        let base = library.join(folder);
        let new = base.join(format!("{name}{suffix}"));
        for old in OLD_NAMES {
            let old = base.join(format!("{old}{suffix}"));
            report(&old, take_over(&old, &new));
        }
    }
    None
}

/// A folder that cannot be moved is no reason not to start: the window then
/// only forgets the theme, and the next start tries again.
fn report(old: &Path, result: io::Result<()>) {
    if let Err(error) = result {
        eprintln!("osnotepad: could not move {}: {error}", old.display());
    }
}

/// Moves `old` (a file or a folder) to `new` and deletes what is left of it.
/// Whatever `new` already has is kept.
fn take_over(old: &Path, new: &Path) -> io::Result<()> {
    let Ok(meta) = old.symlink_metadata() else {
        return Ok(());
    };
    if new.symlink_metadata().is_err() {
        return std::fs::rename(old, new);
    }
    if !meta.is_dir() {
        return std::fs::remove_file(old);
    }
    for entry in std::fs::read_dir(old)? {
        let entry = entry?;
        let target = new.join(entry.file_name());
        if target.symlink_metadata().is_err() {
            std::fs::rename(entry.path(), target)?;
        }
    }
    std::fs::remove_dir_all(old)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    /// A new empty folder, deleted at the end of the test.
    struct Base(PathBuf);

    impl Base {
        fn new(name: &str) -> Self {
            let dir =
                std::env::temp_dir().join(format!("OSNotepad-test-{name}-{}", std::process::id()));
            let _ = fs::remove_dir_all(&dir);
            fs::create_dir_all(&dir).unwrap();
            Self(dir)
        }

        fn write(&self, path: &str, text: &str) {
            let path = self.0.join(path);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, text).unwrap();
        }

        fn read(&self, path: &str) -> String {
            fs::read_to_string(self.0.join(path)).unwrap()
        }

        fn take_over_all(&self) {
            for old in OLD_NAMES {
                take_over(&self.0.join(old), &self.0.join("new")).unwrap();
            }
        }

        fn names(&self) -> Vec<String> {
            let mut names: Vec<_> = fs::read_dir(&self.0)
                .unwrap()
                .map(|e| e.unwrap().file_name().into_string().unwrap())
                .collect();
            names.sort();
            names
        }
    }

    impl Drop for Base {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn nothing_to_take_over() {
        let base = Base::new("nothing");
        base.take_over_all();
        assert!(base.names().is_empty());
    }

    #[test]
    fn an_old_folder_is_renamed() {
        let base = Base::new("rename");
        base.write("in.osworks.notepad-poc/cookies", "theme");
        base.take_over_all();
        assert_eq!(base.names(), ["new"]);
        assert_eq!(base.read("new/cookies"), "theme");
    }

    #[test]
    fn of_two_old_folders_the_newest_wins() {
        let base = Base::new("both");
        base.write("in.osworks.notepad/cookies", "newer");
        base.write("in.osworks.notepad-poc/cookies", "older");
        base.write("in.osworks.notepad-poc/storage/a", "only here");
        base.take_over_all();
        assert_eq!(base.names(), ["new"]);
        assert_eq!(base.read("new/cookies"), "newer");
        assert_eq!(base.read("new/storage/a"), "only here");
    }

    #[test]
    fn what_the_new_folder_has_is_kept() {
        let base = Base::new("kept");
        base.write("new/logs/notepad.log", "log");
        base.write("new/cookies", "current");
        base.write("in.osworks.notepad/cookies", "old");
        base.write("in.osworks.notepad/EBWebView/state", "state");
        base.take_over_all();
        assert_eq!(base.names(), ["new"]);
        assert_eq!(base.read("new/logs/notepad.log"), "log");
        assert_eq!(base.read("new/cookies"), "current");
        assert_eq!(base.read("new/EBWebView/state"), "state");
    }

    #[test]
    fn a_file_is_taken_over_too() {
        let base = Base::new("file");
        base.write("in.osworks.notepad", "newer");
        base.write("in.osworks.notepad-poc", "older");
        base.take_over_all();
        assert_eq!(base.names(), ["new"]);
        assert_eq!(base.read("new"), "newer");
    }
}
