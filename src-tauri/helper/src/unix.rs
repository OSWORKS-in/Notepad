//! `osnotepad-backend`: starts the OSNotepad backend with OSNotepad's own group,
//! `osnotepad` on Linux and `_osnotepad` on macOS.
//!
//! The data folder (`/var/lib/osnotepad`, or `/Library/Application
//! Support/OSNotepad`) can only be opened by that group (NFR-06), so the
//! computer's users cannot read or copy the database. This program is installed
//! setgid with it (mode 2755, see the installer's postinst or postinstall). The
//! desktop window runs it; it then runs the Elixir release, and only that release
//! can reach the data.
//!
//! The window never runs setgid (GTK refuses to). This program is the only setgid
//! part, so it trusts nothing it is given:
//!
//! * the whole environment is cleared; only three variables are passed on, and
//!   each must have the exact shape the window gives it;
//! * the user's name and home folder, which the backend needs on macOS, come from
//!   the system's list of users;
//! * every path is fixed and owned by root;
//! * arguments are ignored;
//! * it refuses to run as root.
//!
//! The process keeps the user's own user id, so backups and exports can be
//! written to the user's USB drive or home folder. Because the group ids differ
//! from the user's, the user cannot attach a debugger to the backend or read
//! its memory or environment.

use std::os::unix::process::CommandExt;
use std::process::{exit, Command};

#[cfg(not(target_os = "macos"))]
mod system {
    pub const RELEASE: &str = "/usr/lib/osnotepad/rel/bin/notepad";
    pub const HOME: &str = "/usr/lib/osnotepad";
    pub const LANG: &str = "C.UTF-8";
    pub const GROUP: &std::ffi::CStr = c"osnotepad";
}

#[cfg(target_os = "macos")]
mod system {
    pub const RELEASE: &str = "/Applications/OSNotepad.app/Contents/Resources/rel/bin/notepad";
    pub const HOME: &str = "/Applications/OSNotepad.app/Contents/Resources";
    // macOS has no C.UTF-8 before version 15.
    pub const LANG: &str = "en_US.UTF-8";
    pub const GROUP: &std::ffi::CStr = c"_osnotepad";
}

use system::{GROUP, HOME, LANG, RELEASE};

pub fn main() {
    // SAFETY: plain libc calls without pointers we own.
    let (uid, egid) = unsafe { (libc::getuid(), libc::getegid()) };

    if uid == 0 {
        fail("OSNotepad must not be run as root. Sign in as a normal user.");
    }

    let Some(gid) = notepad_gid() else {
        fail("OSNotepad's group is missing. Install OSNotepad again.");
    };

    if egid != gid {
        fail("osnotepad-backend is not installed with OSNotepad's group. Install OSNotepad again.");
    }

    // Make the real and saved group ids OSNotepad's too. /bin/sh, which the
    // release's start script uses, drops a group that is only effective, and the
    // backend would then lose access to its own data. (Setting the real id sets
    // the saved one as well.)
    // SAFETY: plain libc call; gid is our current effective gid.
    if unsafe { libc::setregid(gid, gid) } != 0 {
        fail("could not take on OSNotepad's group");
    }

    // New files (the database, its WAL and backups) are for the group only.
    // SAFETY: plain libc call.
    unsafe { libc::umask(0o007) };

    // If the backend crashes, or its user makes it crash, its memory (notes, the
    // secret) is not written to a file.
    let none = libc::rlimit {
        rlim_cur: 0,
        rlim_max: 0,
    };
    // SAFETY: `none` lives until the call is over.
    if unsafe { libc::setrlimit(libc::RLIMIT_CORE, &none) } != 0 {
        fail("could not turn off memory dumps");
    }

    let mut command = Command::new(RELEASE);
    command
        .arg("start")
        .env_clear()
        .env("PATH", "/usr/bin:/bin")
        .env("HOME", HOME)
        .env("LANG", LANG)
        .env("ERL_CRASH_DUMP_SECONDS", "0")
        .env("RELEASE_DISTRIBUTION", "none")
        .env("PHX_SERVER", "true")
        .current_dir("/");

    pass_on(&mut command, "ELIXIRKIT_PUBSUB", true, valid_pubsub_url);
    pass_on(&mut command, "NOTEPAD_LAUNCH_TOKEN", true, valid_token);
    pass_on(&mut command, "PORT", false, valid_port);

    // On Linux the backend finds these out itself (lib/notepad/drives.ex).
    #[cfg(target_os = "macos")]
    match user(uid) {
        Some((name, home)) => {
            command
                .env("NOTEPAD_OS_USER", name)
                .env("NOTEPAD_USER_HOME", home);
        }
        None => fail("This user is not in the Mac's list of users."),
    }

    // exec only returns on failure.
    let error = command.exec();
    fail(&format!("could not start {RELEASE}: {error}"));
}

/// Copies one variable from our environment, if it has the expected shape.
fn pass_on(command: &mut Command, name: &str, required: bool, valid: fn(&str) -> bool) {
    match std::env::var(name) {
        Ok(value) if valid(&value) => {
            command.env(name, value);
        }
        Ok(_) => fail(&format!("{name} has an unexpected value")),
        Err(_) if required => fail(&format!(
            "{name} is not set; start OSNotepad from its menu entry"
        )),
        Err(_) => {}
    }
}

/// `tcp://127.0.0.1:<port>`, the address of the window's ElixirKit channel.
fn valid_pubsub_url(value: &str) -> bool {
    value
        .strip_prefix("tcp://127.0.0.1:")
        .is_some_and(valid_port)
}

/// The window's launch token: 64 lowercase hex characters (32 random bytes).
fn valid_token(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// A TCP port number, 0 to 65535 (0 lets the OS choose).
fn valid_port(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 5
        && value.bytes().all(|b| b.is_ascii_digit())
        && value.parse::<u16>().is_ok()
}

fn notepad_gid() -> Option<libc::gid_t> {
    // SAFETY: getgrnam returns null or a pointer to a static struct that we
    // read before making any other libc call.
    unsafe {
        let group = libc::getgrnam(GROUP.as_ptr());
        if group.is_null() {
            None
        } else {
            Some((*group).gr_gid)
        }
    }
}

/// The user's name and home folder, from the system's list of users.
#[cfg(any(target_os = "macos", test))]
fn user(uid: libc::uid_t) -> Option<(std::ffi::OsString, std::ffi::OsString)> {
    use std::ffi::{CStr, OsStr};
    use std::os::unix::ffi::OsStrExt;
    // SAFETY: getpwuid returns null or a pointer to a static struct with texts
    // that end in a zero; we copy them before making any other libc call.
    unsafe {
        let user = libc::getpwuid(uid);
        if user.is_null() {
            return None;
        }
        let copy = |text| OsStr::from_bytes(CStr::from_ptr(text).to_bytes()).into();
        Some((copy((*user).pw_name), copy((*user).pw_dir)))
    }
}

fn fail(message: &str) -> ! {
    eprintln!("osnotepad-backend: {message}");
    exit(1)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pubsub_url_must_be_loopback_with_a_port() {
        assert!(valid_pubsub_url("tcp://127.0.0.1:41234"));
        assert!(!valid_pubsub_url("tcp://0.0.0.0:41234"));
        assert!(!valid_pubsub_url("tcp://127.0.0.1:"));
        assert!(!valid_pubsub_url("tcp://127.0.0.1:99999"));
        assert!(!valid_pubsub_url("tcp://127.0.0.1:1 -eval x"));
    }

    #[test]
    fn token_must_be_64_hex_characters() {
        assert!(valid_token(&"a1".repeat(32)));
        assert!(!valid_token(&"a1".repeat(31)));
        assert!(!valid_token(&"A1".repeat(32)));
        assert!(!valid_token(&format!("{}\n", "a".repeat(63))));
    }

    #[test]
    fn the_user_comes_from_the_systems_list() {
        assert_eq!(user(0).unwrap().0, "root");
        assert_eq!(user(libc::uid_t::MAX - 5), None);
    }

    #[test]
    fn port_must_be_a_number() {
        assert!(valid_port("0"));
        assert!(valid_port("65535"));
        assert!(!valid_port("65536"));
        assert!(!valid_port("-1"));
        assert!(!valid_port(""));
    }
}
