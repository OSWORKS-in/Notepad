//! Closes the data folder: only the service's account, Windows itself (SYSTEM)
//! and administrators can open it.
//!
//! Before the service, every Windows user could change this folder. So nothing in
//! it is trusted while it is being closed:
//!
//! * each file and folder is opened once, without following a link, and only that
//!   open item is looked at and changed;
//! * a link is deleted, never followed;
//! * the outer folder is closed first, then what is in it.
//!
//! Every user could also read the app's secret. So a new one is made, once: when
//! the folder was not closed yet. Sign-ins made with the old one stop working.
//!
//! The service's account gets the outer folder last. If this is cut off halfway,
//! the folder is still "not closed", and the next install does it all again.

use std::fs::{self, File};
use std::io::{self, Write};
use std::os::windows::fs::OpenOptionsExt;
use std::os::windows::io::AsRawHandle;
use std::path::Path;
use std::ptr::null_mut;

use windows_sys::Win32::Foundation::{ERROR_SUCCESS, HANDLE};
use windows_sys::Win32::Security::{
    AdjustTokenPrivileges, GetKernelObjectSecurity, LookupPrivilegeValueW, SetKernelObjectSecurity,
    DACL_SECURITY_INFORMATION, LUID_AND_ATTRIBUTES, OWNER_SECURITY_INFORMATION,
    SE_PRIVILEGE_ENABLED, TOKEN_ADJUST_PRIVILEGES, TOKEN_PRIVILEGES, TOKEN_QUERY,
};
use windows_sys::Win32::Storage::FileSystem::{
    CreateDirectoryW, FileDispositionInfo, GetFileInformationByHandle, SetFileInformationByHandle,
    BY_HANDLE_FILE_INFORMATION, DELETE, FILE_ATTRIBUTE_DIRECTORY, FILE_ATTRIBUTE_REPARSE_POINT,
    FILE_DISPOSITION_INFO, FILE_FLAG_BACKUP_SEMANTICS, FILE_FLAG_OPEN_REPARSE_POINT,
    FILE_READ_ATTRIBUTES, FILE_SHARE_READ, FILE_SHARE_WRITE, READ_CONTROL, SYNCHRONIZE, WRITE_DAC,
    WRITE_OWNER,
};
use windows_sys::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};

use crate::protocol::ACCOUNT_SID;
use crate::win::{access_text, check, last_error, owned, say, wide, Access, Outcome};

/// The app's secret (config/runtime.exs): 64 random bytes, as text.
const SECRET: &str = "secret_key_base";

// BA: administrators, SY: Windows itself. FA: everything; 0x1301bf: read, write
// and delete, but not change who has access. OICI: also for new files and folders
// in it, ID: as if it came from the folder around it. P: nothing else comes from
// the folder around it.
const ADMINS: &str = "O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)";

fn root_access() -> Outcome<Access> {
    Access::new(&format!("{ADMINS}(A;OICI;0x1301bf;;;{ACCOUNT_SID})"))
}

fn inner_access(flags: &str) -> Outcome<Access> {
    Access::new(&format!(
        "O:BAD:AI(A;{flags};FA;;;SY)(A;{flags};FA;;;BA)(A;{flags};0x1301bf;;;{ACCOUNT_SID})"
    ))
}

/// Makes the folder if it is missing, and closes it. Must run as an administrator,
/// while no backend is running.
pub fn close(root: &Path) -> Outcome<()> {
    take_privileges()?;
    let folder = open_root(root)?;
    let closed = root_access()?;
    if closed_to_others(&rules(&folder)?) && root.join(SECRET).is_file() {
        return Ok(());
    }

    set_access(&folder, &Access::new(ADMINS)?).map_err(|e| at(root, e))?;
    let access = Inner {
        folder: inner_access("OICIID")?,
        file: inner_access("ID")?,
    };
    close_inside(root, &access)?;
    new_secret(root, &access.file)?;
    set_access(&folder, &closed).map_err(|e| at(root, e))
}

struct Inner {
    folder: Access,
    file: Access,
}

/// Opens the data folder itself, or makes it. As long as it is open, nobody can
/// move it away.
fn open_root(root: &Path) -> Outcome<File> {
    for _ in 0..5 {
        match open(root, 0) {
            Ok(folder) if is_folder(&info(&folder).map_err(|e| at(root, e))?) => return Ok(folder),
            // A link, or a file: not made by OSNotepad.
            Ok(other) => {
                drop(other);
                open(root, DELETE)
                    .and_then(|other| delete(&other))
                    .map_err(|e| at(root, e))?;
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => {
                let access = Access::new(ADMINS)?;
                // SAFETY: the path ends in a zero; the rules live until it returns.
                let ok = unsafe { CreateDirectoryW(wide(root).as_ptr(), &access.attributes()) };
                let error = io::Error::last_os_error();
                if ok == 0 && error.kind() != io::ErrorKind::AlreadyExists {
                    return Err(at(root, error));
                }
            }
            Err(e) => return Err(at(root, e)),
        }
    }
    Err(at(root, "it changes while it is being closed"))
}

fn close_inside(folder: &Path, access: &Inner) -> Outcome<()> {
    for entry in fs::read_dir(folder).map_err(|e| at(folder, e))? {
        let path = entry.map_err(|e| at(folder, e))?.path();
        let item = open(&path, DELETE).map_err(|e| at(&path, e))?;
        let info = info(&item).map_err(|e| at(&path, e))?;
        if info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
            delete(&item).map_err(|e| at(&path, e))?;
        } else if is_folder(&info) {
            set_access(&item, &access.folder).map_err(|e| at(&path, e))?;
            drop(item);
            close_inside(&path, access)?;
        } else {
            set_access(&item, &access.file).map_err(|e| at(&path, e))?;
        }
    }
    Ok(())
}

fn at(path: &Path, error: impl std::fmt::Display) -> String {
    format!("cannot close {}: {error}", path.display())
}

/// Opens a file or folder itself, not what a link points to, for changing who has
/// access, and for what else `rights` says. Works for an administrator whatever the
/// access rules say. While it is open, it cannot be moved or replaced.
fn open(path: &Path, rights: u32) -> io::Result<File> {
    fs::OpenOptions::new()
        .access_mode(
            rights | READ_CONTROL | WRITE_DAC | WRITE_OWNER | FILE_READ_ATTRIBUTES | SYNCHRONIZE,
        )
        .share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)
        .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)
}

fn info(item: &File) -> io::Result<BY_HANDLE_FILE_INFORMATION> {
    // SAFETY: plain data that Windows fills in; the handle is open.
    unsafe {
        let mut info = std::mem::zeroed();
        if GetFileInformationByHandle(item.as_raw_handle(), &mut info) == 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(info)
    }
}

/// A real folder, not a link to one.
fn is_folder(info: &BY_HANDLE_FILE_INFORMATION) -> bool {
    info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)
        == FILE_ATTRIBUTE_DIRECTORY
}

/// Deletes exactly the item that is open.
fn delete(item: &File) -> io::Result<()> {
    let info = FILE_DISPOSITION_INFO { DeleteFile: true };
    // SAFETY: the structure is plain data of the size given; the handle is open.
    let ok = unsafe {
        SetFileInformationByHandle(
            item.as_raw_handle(),
            FileDispositionInfo,
            (&raw const info).cast(),
            size_of_val(&info) as u32,
        )
    };
    if ok == 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

const PARTS: u32 = OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION;

/// Sets the owner and the access rules of exactly the item that is open.
fn set_access(item: &File, access: &Access) -> io::Result<()> {
    // SAFETY: the handle is open and the rules are valid.
    if unsafe { SetKernelObjectSecurity(item.as_raw_handle(), PARTS, access.as_ptr()) } == 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

/// The owner and the access rules of the open item, as text.
fn rules(item: &File) -> Outcome<String> {
    let mut size = 0;
    let handle = item.as_raw_handle();
    // SAFETY: with no buffer, Windows only says how large it must be. Then the
    // buffer has that size (u64s, so it is aligned) and lives until the end.
    unsafe {
        GetKernelObjectSecurity(handle, PARTS, null_mut(), 0, &mut size);
        let mut buffer = vec![0u64; (size as usize).div_ceil(8).max(1)];
        let ok =
            GetKernelObjectSecurity(handle, PARTS, buffer.as_mut_ptr().cast(), size, &mut size);
        check(ok, "cannot read who can open the data folder")?;
        access_text(buffer.as_mut_ptr().cast())
    }
}

/// True if `close` finished with a folder that has these rules: it belongs to the
/// administrators (nobody else can make it so), takes no rules from the folder
/// around it, and lets in the service, Windows and administrators, and nobody else.
fn closed_to_others(rules: &str) -> bool {
    let Some((flags, entries)) = rules
        .strip_prefix("O:BAD:")
        .and_then(|rest| rest.split_once('('))
    else {
        return false;
    };
    let who: Vec<&str> = entries
        .trim_end_matches(')')
        .split(")(")
        .map(|entry| entry.rsplit(';').next().unwrap_or_default())
        .collect();
    flags.contains('P')
        && who.contains(&ACCOUNT_SID)
        && who
            .iter()
            .all(|who| ["SY", "BA", ACCOUNT_SID].contains(who))
}

/// Replaces the secret. The new file is complete before it takes the old one's
/// place.
fn new_secret(root: &Path, access: &Access) -> Outcome<()> {
    let mut random = [0u8; 64];
    getrandom::fill(&mut random).map_err(|e| format!("cannot make the secret: {e}"))?;

    let part = root.join(format!("{SECRET}.new"));
    let write = || -> io::Result<()> {
        let mut file = File::create(&part)?;
        file.write_all(base64(&random).as_bytes())?;
        file.sync_all()?;
        drop(file);
        set_access(&open(&part, 0)?, access)?;
        fs::rename(&part, root.join(SECRET))
    };
    write().map_err(say("cannot write the secret"))
}

fn base64(bytes: &[u8]) -> String {
    const LETTERS: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut text = String::new();
    for part in bytes.chunks(3) {
        let bits = part
            .iter()
            .chain(&[0, 0])
            .take(3)
            .fold(0u32, |bits, &b| bits << 8 | u32::from(b));
        for i in 0..4 {
            if i <= part.len() {
                text.push(LETTERS[(bits >> (18 - 6 * i) & 63) as usize] as char);
            } else {
                text.push('=');
            }
        }
    }
    text
}

/// Turns on the rights an administrator has but must ask for: to open and to take
/// over files whose access rules leave administrators out.
fn take_privileges() -> Outcome<()> {
    let mut token: HANDLE = null_mut();
    // SAFETY: plain call; the handle is checked and owned.
    let ok = unsafe {
        OpenProcessToken(
            GetCurrentProcess(),
            TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY,
            &mut token,
        )
    };
    check(ok, "cannot see this program's rights")?;
    let token = owned(token, "cannot see this program's rights")?;

    for name in [
        "SeBackupPrivilege",
        "SeRestorePrivilege",
        "SeTakeOwnershipPrivilege",
    ] {
        let doing = format!("this needs an administrator ({name})");
        // SAFETY: plain data; the name ends in a zero.
        unsafe {
            let mut wanted = TOKEN_PRIVILEGES {
                PrivilegeCount: 1,
                Privileges: [LUID_AND_ATTRIBUTES {
                    Luid: std::mem::zeroed(),
                    Attributes: SE_PRIVILEGE_ENABLED,
                }],
            };
            let luid = &mut wanted.Privileges[0].Luid;
            check(
                LookupPrivilegeValueW(std::ptr::null(), wide(name).as_ptr(), luid),
                &doing,
            )?;
            let ok =
                AdjustTokenPrivileges(token.as_raw_handle(), 0, &wanted, 0, null_mut(), null_mut());
            // It also "succeeds" when the right is not there to be turned on.
            let error = io::Error::last_os_error();
            if ok == 0 || error.raw_os_error() != Some(ERROR_SUCCESS as i32) {
                return Err(last_error(&doing));
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn base64_is_the_standard_one() {
        for (bytes, text) in [
            ("", ""),
            ("f", "Zg=="),
            ("fo", "Zm8="),
            ("foo", "Zm9v"),
            ("foobar", "Zm9vYmFy"),
        ] {
            assert_eq!(base64(bytes.as_bytes()), text);
        }
    }

    fn text(access: &Access) -> String {
        // SAFETY: `access` holds a valid descriptor.
        unsafe { access_text(access.as_ptr()) }.unwrap()
    }

    #[test]
    fn the_access_rules_are_valid() {
        assert!(text(&root_access().unwrap()).contains(ACCOUNT_SID));
        inner_access("ID").unwrap();
        inner_access("OICIID").unwrap();
    }

    #[test]
    fn only_a_folder_that_was_closed_to_the_end_counts_as_closed() {
        assert!(closed_to_others(&text(&root_access().unwrap())));
        let service = format!("(A;OICI;0x1301bf;;;{ACCOUNT_SID})");
        assert!(closed_to_others(&format!(
            "O:BAD:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;BA){service}"
        )));

        for rules in [
            // Cut off before the service got it.
            ADMINS.to_string(),
            // Not made by an administrator.
            format!("O:S-1-5-21-1-2-3-1001D:P(A;OICI;FA;;;SY){service}"),
            // Every Windows user is let in, as before the service.
            format!("{ADMINS}(A;OICI;0x1301bf;;;BU){service}"),
            // Takes rules from the folder around it.
            format!("O:BAD:AI(A;OICI;FA;;;SY){service}"),
            "O:BAD:P".to_string(),
            String::new(),
        ] {
            assert!(!closed_to_others(&rules), "{rules}");
        }
    }
}
