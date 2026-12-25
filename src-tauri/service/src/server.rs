//! Answers the windows on the named pipe, and gives each its own backend.

use std::collections::HashMap;
use std::io::Write;
use std::os::windows::io::{AsRawHandle, OwnedHandle};
use std::path::{Path, PathBuf};
use std::ptr::null_mut;
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::Duration;

use windows_sys::Win32::Foundation::{
    ERROR_INSUFFICIENT_BUFFER, ERROR_NO_DATA, ERROR_PIPE_CONNECTED, HANDLE,
};
use windows_sys::Win32::Security::{
    GetTokenInformation, LookupAccountSidW, RevertToSelf, TokenUser, TOKEN_QUERY, TOKEN_USER,
};
use windows_sys::Win32::Storage::FileSystem::{
    ReadFile, WriteFile, FILE_FLAG_FIRST_PIPE_INSTANCE, FILE_FLAG_OVERLAPPED, PIPE_ACCESS_DUPLEX,
};
use windows_sys::Win32::System::Pipes::{
    ConnectNamedPipe, CreateNamedPipeW, DisconnectNamedPipe, ImpersonateNamedPipeClient,
    PIPE_READMODE_BYTE, PIPE_REJECT_REMOTE_CLIENTS, PIPE_TYPE_BYTE, PIPE_UNLIMITED_INSTANCES,
    PIPE_WAIT,
};
use windows_sys::Win32::System::SystemInformation::GetLocalTime;
use windows_sys::Win32::System::Threading::{GetCurrentThread, OpenThreadToken};

use crate::backend::{Backend, User};
use crate::protocol::{answer, Request, ACCOUNT_SID, MAX_MESSAGE, PIPE};
use crate::win::{check, last_error, overlapped, owned, say, sid_text, wait, wide};
use crate::win::{Access, Done, Outcome};

/// A window sends its request at once; a program that does not is let go.
const REQUEST_TIME: Duration = Duration::from_secs(5);
/// How long a backend has to save and stop when its window is gone.
const GRACE: Duration = Duration::from_secs(5);

/// More windows than this are not needed on one PC, and each takes memory.
const WINDOWS_PER_USER: usize = 8;
const WINDOWS: usize = 32;
/// Connections at one time, also those that have not sent a request.
const CONNECTIONS: usize = 64;

/// A log larger than this starts again when the service starts.
const LOG_SIZE: u64 = 256 * 1024;

pub struct Server {
    release: PathBuf,
    data: PathBuf,
    access: Access,
    /// The number of open windows, by the user's SID.
    windows: Mutex<HashMap<String, usize>>,
    /// Set when the service must stop.
    stop: Arc<OwnedHandle>,
}

// SAFETY: `access` is only read after it is made.
unsafe impl Send for Server {}
// SAFETY: as above; the rest is Sync by itself.
unsafe impl Sync for Server {}

impl Server {
    pub fn new(release: PathBuf, data: PathBuf, stop: Arc<OwnedHandle>) -> Outcome<Server> {
        // The service itself has every right on the pipe. People who are signed in
        // at this PC (IU) and administrators may connect, read and write, but not
        // make the pipe themselves (0x4, "create instance", is left out).
        let access = Access::new(&format!(
            "D:P(A;;FA;;;SY)(A;;FA;;;{ACCOUNT_SID})(A;;0x12019b;;;IU)(A;;0x12019b;;;BA)"
        ))?;
        let logs = data.join("logs");
        std::fs::create_dir_all(&logs).map_err(say("cannot make the log folder"))?;
        let log = log_file(&data);
        if std::fs::metadata(&log).is_ok_and(|m| m.len() > LOG_SIZE) {
            let _ = std::fs::remove_file(&log);
        }
        Ok(Server {
            release,
            data,
            access,
            windows: Mutex::default(),
            stop,
        })
    }

    /// Makes the pipe. Fails if another program has made one with this name, so
    /// that nobody can stand in front of the service.
    pub fn open(&self) -> Outcome<OwnedHandle> {
        self.instance(true)
    }

    /// Answers windows until the service must stop.
    pub fn serve(self: Arc<Self>, first: OwnedHandle) -> Outcome<()> {
        let mut pipe = first;
        let mut connections: Vec<JoinHandle<()>> = Vec::new();
        let result = loop {
            let stop = [self.stop.as_raw_handle()];
            // SAFETY: `overlapped` keeps the operation until Windows is done with it.
            let connected = overlapped(&pipe, &stop, None, |pipe, operation| unsafe {
                ConnectNamedPipe(pipe, operation)
            });
            match connected {
                Ok(Done::Bytes(_)) => {}
                Ok(Done::Failed(e)) if e == ERROR_PIPE_CONNECTED as i32 => {}
                // Somebody came and went again before we looked.
                Ok(Done::Failed(e)) if e == ERROR_NO_DATA as i32 => {
                    // SAFETY: the pipe is open and ours.
                    unsafe { DisconnectNamedPipe(pipe.as_raw_handle()) };
                    continue;
                }
                Ok(Done::Cancelled) => break Ok(()),
                Ok(Done::Failed(e)) => break Err(format!("the pipe failed (error {e})")),
                Err(e) => break Err(e),
            }

            // The next one is made first, so the pipe's name is always ours.
            let next = match self.instance(false) {
                Ok(next) => next,
                Err(e) => break Err(e),
            };
            let connected = std::mem::replace(&mut pipe, next);

            connections.retain(|c| !c.is_finished());
            if connections.len() >= CONNECTIONS {
                continue;
            }
            let server = self.clone();
            match thread::Builder::new().spawn(move || server.connection(&connected)) {
                Ok(connection) => connections.push(connection),
                Err(e) => self.log(&format!("cannot answer a window: {e}")),
            }
        };
        for connection in connections {
            let _ = connection.join();
        }
        result
    }

    fn instance(&self, first: bool) -> Outcome<OwnedHandle> {
        let first = if first {
            FILE_FLAG_FIRST_PIPE_INSTANCE
        } else {
            0
        };
        // SAFETY: the name ends in a zero, and the rules live as long as `self`.
        let pipe = unsafe {
            CreateNamedPipeW(
                wide(PIPE).as_ptr(),
                PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED | first,
                PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                PIPE_UNLIMITED_INSTANCES,
                MAX_MESSAGE as u32,
                MAX_MESSAGE as u32,
                0,
                &self.access.attributes(),
            )
        };
        owned(pipe, "cannot make the pipe")
    }

    /// One window, from its request until it is gone.
    fn connection(&self, pipe: &OwnedHandle) {
        let Some(request) = self.read_request(pipe) else {
            self.refuse(pipe, "the request was not understood");
            return;
        };
        let user = match who(pipe) {
            Ok(user) => user,
            Err(e) => {
                self.log(&e);
                self.refuse(pipe, "Windows did not say who you are");
                return;
            }
        };
        let Some(_place) = Place::take(&self.windows, &user.sid) else {
            self.log(&format!("{}: too many windows", user.name));
            self.refuse(pipe, "too many OSNotepad windows are open");
            return;
        };
        let backend = match Backend::start(&self.release, &self.data, &user, &request) {
            Ok(backend) => backend,
            Err(e) => {
                self.log(&format!("{}: {e}", user.name));
                self.refuse(pipe, "the backend could not be started");
                return;
            }
        };
        if self.write(pipe, &answer(Ok(()))) {
            self.watch(pipe, &backend);
        }
        // Here the backend is ended, if it still runs, and then the pipe is closed.
    }

    /// Waits until the window is gone, the backend has ended or the service must
    /// stop.
    fn watch(&self, pipe: &OwnedHandle, backend: &Backend) {
        let others = [backend.process(), self.stop.as_raw_handle()];
        let mut byte = 0u8;
        // The window sends nothing more, so this read ends when the window goes.
        // SAFETY: `byte` lives until `overlapped` returns.
        let ended = overlapped(pipe, &others, None, |pipe, operation| unsafe {
            ReadFile(pipe, &mut byte, 1, null_mut(), operation)
        });
        if !matches!(ended, Ok(Done::Cancelled)) {
            // The backend sees that its channel to the window is closed, and stops.
            let _ = wait(&others, Some(GRACE));
        }
    }

    fn read_request(&self, pipe: &OwnedHandle) -> Option<Request> {
        let mut text = Vec::new();
        while text.iter().filter(|&&b| b == b'\n').count() < 3 {
            let mut part = [0u8; MAX_MESSAGE];
            let stop = [self.stop.as_raw_handle()];
            // SAFETY: `part` lives until `overlapped` returns.
            let read = overlapped(pipe, &stop, Some(REQUEST_TIME), |pipe, operation| unsafe {
                ReadFile(
                    pipe,
                    part.as_mut_ptr(),
                    part.len() as u32,
                    null_mut(),
                    operation,
                )
            });
            match read {
                Ok(Done::Bytes(n)) if n > 0 => text.extend_from_slice(&part[..n as usize]),
                _ => return None,
            }
            if text.len() > MAX_MESSAGE {
                return None;
            }
        }
        Request::parse(&text)
    }

    fn refuse(&self, pipe: &OwnedHandle, reason: &str) {
        if self.write(pipe, &answer(Err(reason))) {
            // Closing the pipe now could take the answer away: wait until the
            // window has read it and gone.
            let mut byte = 0u8;
            let stop = [self.stop.as_raw_handle()];
            // SAFETY: `byte` lives until `overlapped` returns.
            let _ = overlapped(pipe, &stop, Some(GRACE), |pipe, operation| unsafe {
                ReadFile(pipe, &mut byte, 1, null_mut(), operation)
            });
        }
    }

    fn write(&self, pipe: &OwnedHandle, text: &str) -> bool {
        let stop = [self.stop.as_raw_handle()];
        // SAFETY: `text` lives until `overlapped` returns.
        let written = overlapped(pipe, &stop, Some(REQUEST_TIME), |pipe, operation| unsafe {
            WriteFile(
                pipe,
                text.as_ptr(),
                text.len() as u32,
                null_mut(),
                operation,
            )
        });
        matches!(written, Ok(Done::Bytes(n)) if n as usize == text.len())
    }

    /// Problems only: who starts OSNotepad when is not written down here.
    pub fn log(&self, text: &str) {
        log(&self.data, text);
    }
}

fn log_file(data: &Path) -> PathBuf {
    data.join("logs").join("service.log")
}

pub fn log(data: &Path, text: &str) {
    // SAFETY: SYSTEMTIME is plain data that Windows fills in.
    let now = unsafe {
        let mut now = std::mem::zeroed();
        GetLocalTime(&mut now);
        now
    };
    let line = format!(
        "{:04}-{:02}-{:02} {:02}:{:02}:{:02} {text}\r\n",
        now.wYear, now.wMonth, now.wDay, now.wHour, now.wMinute, now.wSecond
    );
    let file = std::fs::OpenOptions::new()
        .append(true)
        .create(true)
        .open(log_file(data));
    if let Ok(mut file) = file {
        let _ = file.write_all(line.as_bytes());
    }
}

/// One of the windows a user may have open. Given back when it is dropped.
struct Place<'a> {
    windows: &'a Mutex<HashMap<String, usize>>,
    sid: String,
}

impl Place<'_> {
    fn take<'a>(windows: &'a Mutex<HashMap<String, usize>>, sid: &str) -> Option<Place<'a>> {
        let mut open = windows.lock().unwrap_or_else(|e| e.into_inner());
        if open.values().sum::<usize>() >= WINDOWS
            || open.get(sid).is_some_and(|&n| n >= WINDOWS_PER_USER)
        {
            return None;
        }
        *open.entry(sid.into()).or_default() += 1;
        Some(Place {
            windows,
            sid: sid.into(),
        })
    }
}

impl Drop for Place<'_> {
    fn drop(&mut self) {
        let mut open = self.windows.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(n) = open.get_mut(&self.sid) {
            *n -= 1;
            if *n == 0 {
                open.remove(&self.sid);
            }
        }
    }
}

/// Who is at the other end of the pipe. Windows answers this, for the program that
/// sent the request: the window cannot claim to be somebody else.
fn who(pipe: &OwnedHandle) -> Outcome<User> {
    let token = {
        let mut token: HANDLE = null_mut();
        // SAFETY: this thread takes on the window's identity only to look at it,
        // and gives it back at once. It must never go on with another identity,
        // so if that fails the whole service ends.
        let opened = unsafe {
            if ImpersonateNamedPipeClient(pipe.as_raw_handle()) == 0 {
                return Err(last_error("cannot see who is asking"));
            }
            let opened = OpenThreadToken(GetCurrentThread(), TOKEN_QUERY, 1, &mut token);
            let error = last_error("cannot see who is asking");
            if RevertToSelf() == 0 {
                std::process::abort();
            }
            if opened != 0 {
                Ok(())
            } else {
                Err(error)
            }
        };
        opened?;
        owned(token, "cannot see who is asking")?
    };

    let mut size = 0;
    // SAFETY: with no buffer, Windows only says how large it must be.
    unsafe { GetTokenInformation(token.as_raw_handle(), TokenUser, null_mut(), 0, &mut size) };
    // u64s, so the TOKEN_USER in it is aligned.
    let mut buffer = vec![0u64; (size as usize).div_ceil(8).max(1)];
    // SAFETY: the buffer has the size Windows asked for. TOKEN_USER is at its start,
    // and its SID points into the buffer, which lives until the end.
    unsafe {
        let ok = GetTokenInformation(
            token.as_raw_handle(),
            TokenUser,
            buffer.as_mut_ptr().cast(),
            size,
            &mut size,
        );
        check(ok, "cannot see who is asking")?;
        let sid = (*buffer.as_ptr().cast::<TOKEN_USER>()).User.Sid;
        let text = sid_text(sid)?;
        let name = account_name(sid).unwrap_or_else(|| text.clone());
        Ok(User { sid: text, name })
    }
}

/// The account's name without its domain, like `%USERNAME%`.
unsafe fn account_name(sid: windows_sys::Win32::Security::PSID) -> Option<String> {
    let (mut name_size, mut domain_size, mut kind) = (256u32, 256u32, 0);
    for _ in 0..2 {
        let mut name = vec![0u16; name_size as usize];
        let mut domain = vec![0u16; domain_size as usize];
        let ok = LookupAccountSidW(
            std::ptr::null(),
            sid,
            name.as_mut_ptr(),
            &mut name_size,
            domain.as_mut_ptr(),
            &mut domain_size,
            &mut kind,
        );
        if ok != 0 {
            let name = String::from_utf16_lossy(&name[..name_size as usize]);
            return (!name.is_empty()).then_some(name);
        }
        let error = std::io::Error::last_os_error().raw_os_error();
        if error != Some(ERROR_INSUFFICIENT_BUFFER as i32) {
            return None;
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_user_can_have_only_so_many_windows() {
        let windows = Mutex::default();
        let mut places: Vec<_> = (0..WINDOWS_PER_USER)
            .map(|_| Place::take(&windows, "S-1").unwrap())
            .collect();
        assert!(Place::take(&windows, "S-1").is_none());
        assert!(Place::take(&windows, "S-2").is_some());

        places.pop();
        places.push(Place::take(&windows, "S-1").unwrap());
        drop(places);
        assert!(windows.lock().unwrap().is_empty());
    }
}
