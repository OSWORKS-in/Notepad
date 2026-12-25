//! The window's side: asks the service for a backend.

use std::fs::{File, OpenOptions};
use std::io::{Read, Write};
use std::os::windows::fs::OpenOptionsExt;
use std::os::windows::io::AsRawHandle;
use std::ptr::null_mut;
use std::thread;
use std::time::{Duration, Instant};

use windows_sys::Win32::Foundation::{ERROR_FILE_NOT_FOUND, ERROR_PIPE_BUSY};
use windows_sys::Win32::Storage::FileSystem::{
    FILE_GENERIC_READ, FILE_WRITE_DATA, SECURITY_IDENTIFICATION,
};
use windows_sys::Win32::System::Pipes::{GetNamedPipeServerProcessId, PeekNamedPipe};

use crate::protocol::{parse_answer, Request, MAX_MESSAGE, PIPE};
use crate::setup::running_process;
use crate::win::{check, Outcome};

const PAUSE: Duration = Duration::from_millis(100);

/// The open pipe. The backend runs as long as this lives: when it is dropped, or
/// this program ends in any way, the service ends the backend.
pub struct Connection(File);

impl Connection {
    /// Asks the service to start a backend. Waits at most `timeout`, also for the
    /// service itself: Windows may still be starting it.
    pub fn open(request: &Request, timeout: Duration) -> Outcome<Connection> {
        let deadline = Instant::now() + timeout;
        let mut connection = Connection(connect(deadline)?);
        connection.check_service()?;
        connection
            .0
            .write_all(request.to_text().as_bytes())
            .map_err(|e| format!("The OSNotepad service does not answer: {e}"))?;
        parse_answer(&connection.read_line(deadline)).map(|()| connection)
    }

    /// Is the backend still running?
    pub fn is_open(&self) -> bool {
        self.waiting().is_some()
    }

    /// The pipe's name is not enough: another program could have made a pipe with
    /// it while the service was not running.
    fn check_service(&self) -> Outcome<()> {
        let mut server = 0;
        // SAFETY: the handle is open.
        let ok = unsafe { GetNamedPipeServerProcessId(self.0.as_raw_handle(), &mut server) };
        check(ok, "cannot see who answers")?;
        if running_process()? == Some(server) {
            Ok(())
        } else {
            Err("Another program answers in place of the OSNotepad service.".into())
        }
    }

    /// How many bytes can be read now, or `None` when the other side is gone.
    fn waiting(&self) -> Option<u32> {
        let mut bytes = 0;
        // SAFETY: only counts what is there; the null pointers are allowed.
        let ok = unsafe {
            PeekNamedPipe(
                self.0.as_raw_handle(),
                null_mut(),
                0,
                null_mut(),
                &mut bytes,
                null_mut(),
            )
        };
        (ok != 0).then_some(bytes)
    }

    fn read_line(&mut self, deadline: Instant) -> Vec<u8> {
        let mut line = Vec::new();
        while Instant::now() < deadline && line.len() < MAX_MESSAGE && !line.ends_with(b"\n") {
            match self.waiting() {
                Some(0) => thread::sleep(PAUSE),
                Some(_) => {
                    let mut byte = [0];
                    match self.0.read(&mut byte) {
                        Ok(1) => line.push(byte[0]),
                        _ => break,
                    }
                }
                None => break,
            }
        }
        line
    }
}

/// Opens the pipe. The service may learn who we are, but not act as us
/// (SECURITY_IDENTIFICATION).
fn connect(deadline: Instant) -> Outcome<File> {
    loop {
        let pipe = OpenOptions::new()
            .access_mode(FILE_GENERIC_READ | FILE_WRITE_DATA)
            .security_qos_flags(SECURITY_IDENTIFICATION)
            .open(PIPE);
        let error = match pipe {
            Ok(pipe) => return Ok(pipe),
            Err(error) => error,
        };
        let code = error.raw_os_error().unwrap_or(0) as u32;
        if !matches!(code, ERROR_FILE_NOT_FOUND | ERROR_PIPE_BUSY) {
            return Err(format!("The OSNotepad service does not answer: {error}"));
        }
        if Instant::now() > deadline {
            return Err(
                "The OSNotepad service is not running. Restart the computer. If that does not help, \
                 install OSNotepad again."
                    .into(),
            );
        }
        thread::sleep(PAUSE);
    }
}
