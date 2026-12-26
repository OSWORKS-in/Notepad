//! One backend: the bundled Elixir release, started for one window.
//!
//! It runs under the service's account, in a job object: when the job ends, every
//! program in it ends, and Windows ends the job itself if the service dies. Its
//! environment is made here from nothing, like the Linux helper does.
//!
//! Each backend gets two private folders in the data folder, deleted with it:
//!
//! * `temp\<random>`: for its temporary files;
//! * `handover\<random>`: to hand files over to the window, because the backend
//!   cannot open the person's own folders. The window may read the files the
//!   backend puts in `out`, and write into the empty files the backend makes in
//!   `in`. It can make, rename or delete nothing there, and nobody else can open
//!   them (see lib/notepad/user_files.ex).

use std::collections::BTreeMap;
use std::ffi::OsString;
use std::os::windows::ffi::OsStrExt;
use std::os::windows::io::{AsRawHandle, OwnedHandle};
use std::path::{Path, PathBuf};
use std::ptr::null;
use std::thread;
use std::time::Duration;

use windows_sys::Win32::Foundation::HANDLE;
use windows_sys::Win32::Storage::FileSystem::{
    CreateDirectoryW, FILE_GENERIC_READ, FILE_GENERIC_WRITE, FILE_READ_ATTRIBUTES,
};
use windows_sys::Win32::System::JobObjects::{
    AssignProcessToJobObject, CreateJobObjectW, JobObjectExtendedLimitInformation,
    SetInformationJobObject, TerminateJobObject, JOBOBJECT_EXTENDED_LIMIT_INFORMATION,
    JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
};
use windows_sys::Win32::System::Threading::{
    CreateProcessW, ResumeThread, CREATE_NO_WINDOW, CREATE_SUSPENDED, CREATE_UNICODE_ENVIRONMENT,
    PROCESS_INFORMATION, STARTUPINFOW,
};

use crate::protocol::{Request, ACCOUNT_SID};
use crate::win::{self, check, owned, say, wide, Access, Outcome};

/// What the person may do with the files in `out`: read them.
const READ: u32 = FILE_GENERIC_READ;

/// And with the files in `in`: write into them, not read them. Windows asks for
/// FILE_READ_ATTRIBUTES each time it opens a file, also only to write, and refuses
/// to open it without. (FILE_GENERIC_READ already has it.)
const WRITE: u32 = FILE_GENERIC_WRITE | FILE_READ_ATTRIBUTES;

/// The person at the window, as Windows knows them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct User {
    pub sid: String,
    pub name: String,
}

pub struct Backend {
    process: OwnedHandle,
    job: OwnedHandle,
    // Dropped last: the folders can only go once no program uses them.
    _folders: Folders,
}

impl Backend {
    /// `release` is the folder of the bundled release, `data` the data folder.
    pub fn start(release: &Path, data: &Path, user: &User, request: &Request) -> Outcome<Backend> {
        let folders = Folders::new(data, user)?;
        let system = system_root()?;
        let job = new_job()?;

        let script = release.join("bin").join("notepad.bat");
        if !script.is_file() {
            return Err(format!("{} is missing", script.display()));
        }
        let cmd = system.join("System32").join("cmd.exe");
        // With /s, cmd takes away the outer quotes and runs what is between them.
        // /d: no AutoRun commands from the registry.
        let mut line = OsString::from("cmd.exe /d /s /c \"\"");
        line.push(&script);
        line.push("\" start\"");
        let mut line = wide(line);
        let environment = environment_block(&environment(&system, &folders, user, request)?);

        // SAFETY: both are plain data, and all zeros is their empty value.
        let mut startup: STARTUPINFOW = unsafe { std::mem::zeroed() };
        startup.cb = size_of::<STARTUPINFOW>() as u32;
        let mut made: PROCESS_INFORMATION = unsafe { std::mem::zeroed() };
        // Suspended, so that it is in the job before it can start anything else.
        // SAFETY: every pointer is valid for the call, and the texts end in zeros.
        let ok = unsafe {
            CreateProcessW(
                wide(&cmd).as_ptr(),
                line.as_mut_ptr(),
                null(),
                null(),
                0,
                CREATE_SUSPENDED | CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT,
                environment.as_ptr().cast(),
                wide(&folders.temp).as_ptr(),
                &startup,
                &mut made,
            )
        };
        check(ok, "cannot start the backend")?;
        let process = owned(made.hProcess, "cannot start the backend")?;
        let thread = owned(made.hThread, "cannot start the backend")?;

        let backend = Backend {
            process,
            job,
            _folders: folders,
        };
        // SAFETY: both handles are open. If this fails, the process is still
        // suspended, and is ended here because the job cannot do it.
        unsafe {
            if AssignProcessToJobObject(backend.job.as_raw_handle(), backend.process()) == 0 {
                let error = win::last_error("cannot put the backend in its job");
                windows_sys::Win32::System::Threading::TerminateProcess(backend.process(), 1);
                return Err(error);
            }
            if ResumeThread(thread.as_raw_handle()) == u32::MAX {
                return Err(win::last_error("cannot start the backend"));
            }
        }
        Ok(backend)
    }

    /// For waiting until the backend has ended by itself.
    pub fn process(&self) -> HANDLE {
        self.process.as_raw_handle()
    }
}

impl Drop for Backend {
    /// Ends whatever is still running. The database is safe: SQLite undoes a
    /// change that was cut off.
    fn drop(&mut self) {
        // SAFETY: the job is open and holds only this backend's programs.
        unsafe { TerminateJobObject(self.job.as_raw_handle(), 1) };
        let _ = win::wait(&[self.process()], Some(Duration::from_secs(10)));
    }
}

/// A job that ends its programs when its last handle is closed.
fn new_job() -> Outcome<OwnedHandle> {
    // SAFETY: plain calls; the structure is plain data of the size given.
    unsafe {
        let job = owned(CreateJobObjectW(null(), null()), "cannot make a job")?;
        let mut limits: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
        limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        let ok = SetInformationJobObject(
            job.as_raw_handle(),
            JobObjectExtendedLimitInformation,
            (&raw const limits).cast(),
            size_of_val(&limits) as u32,
        );
        check(ok, "cannot set up the job")?;
        Ok(job)
    }
}

fn system_root() -> Outcome<PathBuf> {
    std::env::var_os("SystemRoot")
        .map(PathBuf::from)
        .ok_or_else(|| "SystemRoot is not set".into())
}

/// The backend's whole environment. Nothing comes from the window but the two
/// checked values of its request.
fn environment(
    system: &Path,
    folders: &Folders,
    user: &User,
    request: &Request,
) -> Outcome<BTreeMap<&'static str, OsString>> {
    let system32 = system.join("System32");
    let mut path = system32.clone().into_os_string();
    path.push(";");
    path.push(system);

    let temp = folders.temp.as_os_str();
    let mut env = BTreeMap::from([
        ("ComSpec", system32.join("cmd.exe").into_os_string()),
        ("PATH", path),
        ("PATHEXT", ".COM;.EXE;.BAT;.CMD".into()),
        ("OS", "Windows_NT".into()),
        ("SystemDrive", drive_of(system)),
        ("SystemRoot", system.into()),
        ("windir", system.into()),
        (
            "ProgramData",
            std::env::var_os("ProgramData").ok_or("ProgramData is not set")?,
        ),
        // The backend has no home of its own: whatever a library wants to keep in
        // one goes when the window goes.
        ("APPDATA", temp.into()),
        ("LOCALAPPDATA", temp.into()),
        ("USERPROFILE", temp.into()),
        ("TEMP", temp.into()),
        ("TMP", temp.into()),
        ("RELEASE_TMP", temp.into()),
        ("PHX_SERVER", "true".into()),
        ("RELEASE_DISTRIBUTION", "none".into()),
        // Unused without distribution, but the script reads a file for it when unset.
        ("RELEASE_COOKIE", win::random_hex(32)?.into()),
        // Never write a crash dump: it would hold the text of notes.
        ("ERL_CRASH_DUMP_SECONDS", "0".into()),
        ("ELIXIRKIT_PUBSUB", request.pubsub_url.clone().into()),
        ("NOTEPAD_LAUNCH_TOKEN", request.token.clone().into()),
        ("NOTEPAD_OS_USER", user.name.clone().into()),
        ("NOTEPAD_HANDOVER_DIR", folders.handover.clone().into()),
    ]);
    let drive = drive_of(&folders.temp);
    let rest = folders.temp.to_string_lossy()[drive.len()..].to_string();
    env.insert("HOMEDRIVE", drive);
    env.insert("HOMEPATH", rest.into());
    Ok(env)
}

/// `C:` of `C:\ProgramData\…`.
fn drive_of(path: &Path) -> OsString {
    match path.components().next() {
        Some(std::path::Component::Prefix(prefix)) => prefix.as_os_str().into(),
        _ => OsString::new(),
    }
}

/// `NAME=value` texts, each ending in a zero, with one more zero at the end.
/// Windows wants them in the order of their names, whatever their case.
fn environment_block(env: &BTreeMap<&'static str, OsString>) -> Vec<u16> {
    let mut entries: Vec<_> = env.iter().collect();
    entries.sort_by_key(|(name, _)| name.to_ascii_uppercase());
    let mut block = Vec::new();
    for (name, value) in entries {
        block.extend(name.encode_utf16());
        block.push(u16::from(b'='));
        block.extend(value.encode_wide().filter(|&c| c != 0));
        block.push(0);
    }
    block.push(0);
    block
}

struct Folders {
    temp: PathBuf,
    handover: PathBuf,
}

impl Folders {
    fn new(data: &Path, user: &User) -> Outcome<Folders> {
        let id = win::random_hex(16)?;
        let folders = Folders {
            temp: data.join("temp").join(&id),
            handover: data.join("handover").join(&id),
        };
        for folder in [&folders.temp, &folders.handover] {
            std::fs::create_dir_all(folder).map_err(say("cannot make a private folder"))?;
        }
        make_handover(&folders.handover.join("out"), &user.sid, READ)?;
        make_handover(&folders.handover.join("in"), &user.sid, WRITE)?;
        Ok(folders)
    }
}

impl Drop for Folders {
    fn drop(&mut self) {
        for folder in [&self.temp, &self.handover] {
            // A program that was just ended can keep a file open for a moment.
            for _ in 0..20 {
                match std::fs::remove_dir_all(folder) {
                    Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
                        thread::sleep(Duration::from_millis(100));
                    }
                    _ => break,
                }
            }
        }
    }
}

/// Makes a folder that is open to the service, Windows and administrators. The
/// person gets only `rights`, and only on the files in it (OI: inherited by
/// files, IO: not on the folder itself).
fn make_handover(folder: &Path, sid: &str, rights: u32) -> Outcome<()> {
    let access = Access::new(&format!(
        "D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FA;;;{ACCOUNT_SID})(A;OIIO;{rights:#x};;;{sid})"
    ))?;
    // SAFETY: the path ends in a zero, and the rules live until the call returns.
    let ok = unsafe { CreateDirectoryW(wide(folder).as_ptr(), &access.attributes()) };
    check(ok, "cannot make the handover folder")
}

/// Deletes what an earlier run of the service could not (a power cut, for
/// example).
pub fn delete_leftovers(data: &Path) {
    for folder in ["temp", "handover"] {
        let _ = std::fs::remove_dir_all(data.join(folder));
    }
}
