//! The person's own folders, for the backend (Windows).
//!
//! On Windows the backend runs in the OSNotepad service, under an account that can
//! open no person's folders. The window can: it runs as the person. So the backend
//! asks it (lib/notepad/user_files.ex) to
//!
//! * say where the home folder and the drives are (`places`);
//! * look if a folder is there (`check`);
//! * save a finished backup or export in the folder the person chose (`save`);
//! * read the backup the person wants to restore (`open`).
//!
//! The backend asks on the topic "files" and gets the answer on "files-done", both
//! JSON, with the same `id`. The files change hands in a private folder that only
//! this person and the service can use (service/src/backend.rs). The window opens
//! every path with the person's own rights, so nothing can be saved or read here
//! that the person could not save or read without OSNotepad.

use std::fs::{self, File, OpenOptions};
use std::io;
use std::path::{Path, PathBuf};

use serde::Deserialize;
use serde_json::{json, Value};

#[derive(Deserialize)]
struct Request {
    id: u64,
    #[serde(flatten)]
    what: What,
}

#[derive(Deserialize)]
#[serde(tag = "do", rename_all = "lowercase")]
enum What {
    Places,
    Check {
        folder: PathBuf,
    },
    Save {
        from: PathBuf,
        folder: PathBuf,
        name: String,
    },
    Open {
        path: PathBuf,
        to: PathBuf,
    },
}

/// Does what the backend asks and returns the answer, or `None` if the request
/// cannot be read. Copying can take long, so call this on its own thread.
pub fn answer(request: &[u8]) -> Option<Vec<u8>> {
    let Request { id, what } = serde_json::from_slice(request).ok()?;
    let result = match what {
        What::Places => Ok(places()),
        What::Check { folder } => check(&folder).map(|()| Value::Null),
        What::Save { from, folder, name } => save(&from, &folder, &name).map(Value::String),
        What::Open { path, to } => open(&path, &to).map(|()| Value::Null),
    };
    let answer = match result {
        Ok(value) => json!({"id": id, "ok": value}),
        Err(e) => json!({"id": id, "error": reason(&e)}),
    };
    Some(answer.to_string().into_bytes())
}

/// The name Erlang uses for an error, as lib/notepad/user_files.ex knows them.
fn reason(error: &io::Error) -> &'static str {
    match error.kind() {
        io::ErrorKind::NotFound => "enoent",
        io::ErrorKind::PermissionDenied => "eacces",
        io::ErrorKind::StorageFull => "enospc",
        io::ErrorKind::ReadOnlyFilesystem => "erofs",
        io::ErrorKind::FileTooLarge => "efbig",
        _ => "eio",
    }
}

/// The home folder, and every drive that is ready but the system's: USB sticks,
/// memory cards, second disks and network drives.
fn places() -> Value {
    let system = std::env::var("SystemDrive").unwrap_or_else(|_| "C:".into());
    let drives: Vec<Value> = ('D'..='Z')
        .map(|letter| format!("{letter}:"))
        .filter(|name| !name.eq_ignore_ascii_case(&system))
        .map(|name| (format!("{name}/"), name))
        .filter(|(path, _)| Path::new(path).is_dir())
        .map(|(path, name)| json!({"name": name, "path": path}))
        .collect();
    let home = std::env::var("USERPROFILE")
        .ok()
        .filter(|home| Path::new(home).is_dir());
    json!({"home": home, "drives": drives})
}

fn check(folder: &Path) -> io::Result<()> {
    if folder.is_dir() {
        Ok(())
    } else {
        Err(io::ErrorKind::NotFound.into())
    }
}

/// Copies the finished file `from` into the folder, and returns its name there. It
/// gets its name only when it is complete and on the disk, so a pulled USB stick
/// never leaves half a file under a real name. No file is ever replaced.
fn save(from: &Path, folder: &Path, name: &str) -> io::Result<String> {
    if Path::new(name).file_name() != Some(name.as_ref()) {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    check(folder)?;
    let mut from = File::open(from)?;
    let mut number = 1;
    loop {
        let name = numbered(name, number);
        let path = folder.join(&name);
        number += 1;
        if fs::symlink_metadata(&path).is_ok() {
            continue;
        }
        let mut part = path.clone().into_os_string();
        part.push(".part");
        let mut file = match OpenOptions::new().write(true).create_new(true).open(&part) {
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            file => file?,
        };
        let copied = io::copy(&mut from, &mut file).and_then(|_| file.sync_all());
        drop(file);
        let saved = copied.and_then(|()| fs::rename(&part, &path));
        if saved.is_err() {
            let _ = fs::remove_file(&part);
        }
        return saved.map(|()| name);
    }
}

/// `Rent.pdf`, `Rent (2).pdf`, `Rent (3).pdf`…
fn numbered(name: &str, number: u32) -> String {
    match (number, name.rsplit_once('.')) {
        (1, _) => name.into(),
        (n, Some((stem, extension))) if !stem.is_empty() => format!("{stem} ({n}).{extension}"),
        (n, _) => format!("{name} ({n})"),
    }
}

/// Copies the file the person chose into `to`, an empty file the backend made.
fn open(path: &Path, to: &Path) -> io::Result<()> {
    if !fs::metadata(path)?.is_file() {
        return Err(io::ErrorKind::NotFound.into());
    }
    let mut from = File::open(path)?;
    let mut to = OpenOptions::new().write(true).open(to)?;
    io::copy(&mut from, &mut to)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Folder(PathBuf);

    impl Folder {
        fn new(name: &str) -> Folder {
            let folder =
                std::env::temp_dir().join(format!("osnotepad-files-{}-{name}", std::process::id()));
            fs::create_dir(&folder).unwrap();
            Folder(folder)
        }

        fn file(&self, name: &str, text: &str) -> PathBuf {
            let path = self.0.join(name);
            fs::write(&path, text).unwrap();
            path
        }

        fn names(&self) -> Vec<String> {
            let mut names: Vec<_> = fs::read_dir(&self.0)
                .unwrap()
                .map(|entry| entry.unwrap().file_name().into_string().unwrap())
                .collect();
            names.sort();
            names
        }
    }

    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn ask(request: Value) -> Value {
        let answer = answer(request.to_string().as_bytes()).unwrap();
        serde_json::from_slice(&answer).unwrap()
    }

    #[test]
    fn saves_a_file_and_never_replaces_one() {
        let (handover, chosen) = (Folder::new("out"), Folder::new("chosen"));
        let from = handover.file("1a2b", "new");
        chosen.file("வாடகை.pdf", "old");
        chosen.file("வாடகை (2).pdf.part", "half");

        let answer = ask(json!({"id": 7, "do": "save", "from": from,
            "folder": chosen.0, "name": "வாடகை.pdf"}));

        let path = chosen.0.join("வாடகை (3).pdf");
        assert_eq!(answer, json!({"id": 7, "ok": "வாடகை (3).pdf"}));
        assert_eq!(fs::read_to_string(path).unwrap(), "new");
        assert_eq!(
            fs::read_to_string(chosen.0.join("வாடகை.pdf")).unwrap(),
            "old"
        );
        assert_eq!(chosen.names().len(), 3);
    }

    #[test]
    fn saves_only_in_the_chosen_folder() {
        let (handover, chosen) = (Folder::new("out2"), Folder::new("chosen2"));
        let from = handover.file("1a2b", "new");
        for name in ["../x.pdf", "a/b.pdf", "..", "", "/x.pdf"] {
            let answer = ask(json!({"id": 1, "do": "save", "from": from,
                "folder": chosen.0, "name": name}));
            assert_eq!(answer, json!({"id": 1, "error": "eio"}), "{name}");
        }
        let gone = chosen.0.join("gone");
        let answer = ask(json!({"id": 2, "do": "save", "from": from,
            "folder": gone, "name": "x.pdf"}));
        assert_eq!(answer, json!({"id": 2, "error": "enoent"}));
        assert!(chosen.names().is_empty());
    }

    #[test]
    fn reads_the_chosen_file_into_the_one_the_backend_made() {
        let (handover, chosen) = (Folder::new("in"), Folder::new("chosen3"));
        let path = chosen.file("a.npbak", "backup");
        let to = handover.file("3c4d", "");

        let answer = ask(json!({"id": 3, "do": "open", "path": path, "to": to}));
        assert_eq!(answer, json!({"id": 3, "ok": null}));
        assert_eq!(fs::read_to_string(&to).unwrap(), "backup");

        // A folder is no backup, and a file is only written where the backend
        // made one.
        let answer = ask(json!({"id": 4, "do": "open", "path": chosen.0, "to": to}));
        assert_eq!(answer, json!({"id": 4, "error": "enoent"}));
        let answer = ask(json!({"id": 5, "do": "open", "path": path,
            "to": handover.0.join("new")}));
        assert_eq!(answer, json!({"id": 5, "error": "enoent"}));
        assert_eq!(handover.names(), ["3c4d"]);
    }

    #[test]
    fn checks_folders_and_lists_places() {
        let chosen = Folder::new("chosen4");
        let file = chosen.file("a", "");
        let check = |folder: &Path| ask(json!({"id": 1, "do": "check", "folder": folder}));
        assert_eq!(check(&chosen.0), json!({"id": 1, "ok": null}));
        assert_eq!(check(&file), json!({"id": 1, "error": "enoent"}));

        assert!(ask(json!({"id": 1, "do": "places"}))["ok"]["drives"].is_array());
        assert!(answer(b"{\"id\": 1, \"do\": \"delete\"}").is_none());
        assert!(answer(b"files").is_none());
    }

    #[test]
    fn numbers_come_before_the_extension() {
        assert_eq!(numbered("12 - v1.2.pdf", 1), "12 - v1.2.pdf");
        assert_eq!(numbered("12 - v1.2.pdf", 2), "12 - v1.2 (2).pdf");
        assert_eq!(numbered("notes", 3), "notes (3)");
    }
}
