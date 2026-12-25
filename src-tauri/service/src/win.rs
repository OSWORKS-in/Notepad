//! Small safe wrappers around the Windows calls the service needs.

use std::ffi::{c_void, OsStr};
use std::io;
use std::os::windows::ffi::OsStrExt;
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use std::path::PathBuf;
use std::ptr::{null, null_mut};
use std::time::Duration;

use windows_sys::core::PWSTR;
use windows_sys::Win32::Foundation::{
    LocalFree, ERROR_IO_PENDING, HANDLE, WAIT_OBJECT_0, WAIT_TIMEOUT,
};
use windows_sys::Win32::Security::Authorization::{
    ConvertSecurityDescriptorToStringSecurityDescriptorW, ConvertSidToStringSidW,
    ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1,
};
use windows_sys::Win32::Security::{
    DACL_SECURITY_INFORMATION, OWNER_SECURITY_INFORMATION, PSECURITY_DESCRIPTOR, PSID,
    SECURITY_ATTRIBUTES,
};
use windows_sys::Win32::System::Threading::{CreateEventW, WaitForMultipleObjects, INFINITE};
use windows_sys::Win32::System::IO::{CancelIoEx, GetOverlappedResult, OVERLAPPED};

/// What went wrong, for the log and for the installer.
pub type Outcome<T> = Result<T, String>;

/// Text as Windows wants it: UTF-16 with a zero at the end.
pub fn wide(text: impl AsRef<OsStr>) -> Vec<u16> {
    text.as_ref().encode_wide().chain(Some(0)).collect()
}

/// Checks what a Windows call returned, and says what was being done if it failed.
pub fn check(ok: i32, doing: &str) -> Outcome<()> {
    if ok != 0 {
        Ok(())
    } else {
        Err(last_error(doing))
    }
}

pub fn last_error(doing: &str) -> String {
    say(doing)(io::Error::last_os_error())
}

/// For `map_err`: puts what was being done before the error.
pub fn say(doing: &str) -> impl Fn(io::Error) -> String + '_ {
    move |error| format!("{doing}: {error}")
}

/// The app's shared folder, `%ProgramData%\OSNotepad`.
pub fn data_folder() -> Outcome<PathBuf> {
    let base = std::env::var_os("ProgramData").ok_or("ProgramData is not set")?;
    Ok(PathBuf::from(base).join("OSNotepad"))
}

/// The folder this program is installed in.
pub fn install_folder() -> Outcome<PathBuf> {
    let exe = std::env::current_exe().map_err(say("cannot find this program"))?;
    Ok(exe
        .parent()
        .ok_or("cannot find this program's folder")?
        .into())
}

/// `bytes` random bytes in hex.
pub fn random_hex(bytes: usize) -> Outcome<String> {
    let mut random = vec![0u8; bytes];
    getrandom::fill(&mut random).map_err(|e| format!("cannot make random bytes: {e}"))?;
    Ok(random.iter().map(|b| format!("{b:02x}")).collect())
}

/// Who may do what with a file, a folder or the pipe (a security descriptor).
pub struct Access(PSECURITY_DESCRIPTOR);

impl Access {
    /// From Windows' text form (SDDL).
    pub fn new(sddl: &str) -> Outcome<Access> {
        let mut descriptor = null_mut();
        // SAFETY: the text ends in a zero, and the result is freed in `drop`.
        let ok = unsafe {
            ConvertStringSecurityDescriptorToSecurityDescriptorW(
                wide(sddl).as_ptr(),
                SDDL_REVISION_1,
                &mut descriptor,
                null_mut(),
            )
        };
        check(ok, "cannot read the access rules")?;
        Ok(Access(descriptor))
    }

    pub fn as_ptr(&self) -> PSECURITY_DESCRIPTOR {
        self.0
    }

    /// For the calls that make something new with these rules.
    pub fn attributes(&self) -> SECURITY_ATTRIBUTES {
        SECURITY_ATTRIBUTES {
            nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
            lpSecurityDescriptor: self.0,
            bInheritHandle: 0,
        }
    }
}

impl Drop for Access {
    fn drop(&mut self) {
        // SAFETY: Windows allocated it for us, and nothing else frees it.
        unsafe { LocalFree(self.0) };
    }
}

/// The owner and the access rules as text, in Windows' own standard form.
///
/// # Safety
/// `descriptor` must point to a valid security descriptor.
pub unsafe fn access_text(descriptor: PSECURITY_DESCRIPTOR) -> Outcome<String> {
    let mut text: PWSTR = null_mut();
    let ok = ConvertSecurityDescriptorToStringSecurityDescriptorW(
        descriptor,
        SDDL_REVISION_1,
        OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
        &mut text,
        null_mut(),
    );
    check(ok, "cannot read the access rules")?;
    Ok(take_text(text))
}

/// An account's id as text, `S-1-5-…`.
///
/// # Safety
/// `sid` must point to a valid SID.
pub unsafe fn sid_text(sid: PSID) -> Outcome<String> {
    let mut text: PWSTR = null_mut();
    check(
        ConvertSidToStringSidW(sid, &mut text),
        "cannot read the account's id",
    )?;
    Ok(take_text(text))
}

/// Copies a text that Windows allocated with LocalAlloc, and frees it.
unsafe fn take_text(text: PWSTR) -> String {
    let len = (0..).take_while(|&i| *text.add(i) != 0).count();
    let copy = String::from_utf16_lossy(std::slice::from_raw_parts(text, len));
    LocalFree(text as *mut c_void);
    copy
}

/// A handle that a Windows call returned, or the error.
pub fn owned(handle: HANDLE, doing: &str) -> Outcome<OwnedHandle> {
    if handle.is_null() || handle as isize == -1 {
        return Err(last_error(doing));
    }
    // SAFETY: a new, open handle that belongs to us alone.
    Ok(unsafe { OwnedHandle::from_raw_handle(handle) })
}

/// An event that stays set until it is reset.
pub fn new_event() -> Outcome<OwnedHandle> {
    // SAFETY: plain call; the handle is checked and owned.
    owned(
        unsafe { CreateEventW(null(), 1, 0, null()) },
        "cannot make an event",
    )
}

/// Waits until one of the handles is set. Gives its position, or `None` when the
/// time is over.
pub fn wait(handles: &[HANDLE], timeout: Option<Duration>) -> Outcome<Option<usize>> {
    let timeout = timeout.map_or(INFINITE, |t| t.as_millis() as u32);
    // SAFETY: the handles are open for as long as the caller borrows them.
    let result =
        unsafe { WaitForMultipleObjects(handles.len() as u32, handles.as_ptr(), 0, timeout) };
    if result == WAIT_TIMEOUT {
        return Ok(None);
    }
    let index = result.wrapping_sub(WAIT_OBJECT_0) as usize;
    if index < handles.len() {
        Ok(Some(index))
    } else {
        Err(last_error("cannot wait"))
    }
}

/// How an operation on the pipe ended.
pub enum Done {
    /// With this many bytes.
    Bytes(u32),
    /// It failed with this error code.
    Failed(i32),
    /// It was cancelled: another handle was set first, or the time was over.
    Cancelled,
}

/// Runs one overlapped operation on `file` to its end. It is cancelled when one of
/// `others` is set or the time is over. So the buffer and the OVERLAPPED that
/// `start` was given are never used by Windows after this returns.
pub fn overlapped(
    file: &OwnedHandle,
    others: &[HANDLE],
    timeout: Option<Duration>,
    start: impl FnOnce(HANDLE, *mut OVERLAPPED) -> i32,
) -> Outcome<Done> {
    let event = new_event()?;
    // SAFETY: OVERLAPPED is plain data, and all zeros is its empty value.
    let mut operation: OVERLAPPED = unsafe { std::mem::zeroed() };
    operation.hEvent = event.as_raw_handle();

    let file = file.as_raw_handle();
    if start(file, &mut operation) == 0 {
        let error = io::Error::last_os_error().raw_os_error().unwrap_or(0);
        if error != ERROR_IO_PENDING as i32 {
            return Ok(Done::Failed(error));
        }
    }

    let mut handles = vec![event.as_raw_handle()];
    handles.extend_from_slice(others);
    let ended = wait(&handles, timeout);

    let mut bytes = 0;
    if !matches!(ended, Ok(Some(0))) {
        // SAFETY: cancels only this operation.
        unsafe { CancelIoEx(file, &operation) };
    }
    // SAFETY: waits until Windows has finished with `operation`.
    let ok = unsafe { GetOverlappedResult(file, &operation, &mut bytes, 1) };
    let error = io::Error::last_os_error().raw_os_error().unwrap_or(0);
    match ended? {
        Some(0) if ok != 0 => Ok(Done::Bytes(bytes)),
        Some(0) => Ok(Done::Failed(error)),
        _ => Ok(Done::Cancelled),
    }
}
