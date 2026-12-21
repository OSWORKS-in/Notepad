//! `osworks-notepad-backend`: starts the Notepad backend with the
//! `osworks-notepad` group.
//!
//! The database in `/var/lib/osworks-notepad` can only be opened by the
//! `osworks-notepad` group (NFR-06), so other OS users cannot read or copy it.
//! This program is installed setgid `osworks-notepad` (mode 2755, see the
//! package's postinst). The desktop window runs it; it then runs the Elixir
//! release, and only that release can reach the data.
//!
//! The window (GTK) never runs setgid, because GTK refuses to. This program is
//! the only setgid part, so it trusts nothing it is given:
//!
//! * the whole environment is cleared; only three variables are passed on, and
//!   each must have the exact shape the window gives it;
//! * every path is fixed and owned by root;
//! * arguments are ignored;
//! * it refuses to run as root.
//!
//! The process keeps the user's own user id, so backups and CSV files can be
//! written to the user's USB drive or home folder. Because the group ids differ
//! from the user's, the user cannot attach a debugger to the backend or read
//! its memory or environment.

use std::ffi::CStr;
use std::os::unix::process::CommandExt;
use std::process::{exit, Command};

const RELEASE: &str = "/usr/lib/osworks-notepad/rel/bin/notepad";
const HOME: &str = "/usr/lib/osworks-notepad";
const GROUP: &CStr = c"osworks-notepad";

pub fn main() {
    // SAFETY: plain libc calls without pointers we own.
    let (uid, egid) = unsafe { (libc::getuid(), libc::getegid()) };

    if uid == 0 {
        fail("Notepad must not be run as root. Sign in as a normal user.");
    }

    let Some(gid) = notepad_gid() else {
        fail("The \"osworks-notepad\" group is missing. Reinstall the osworks-notepad package.");
    };

    if egid != gid {
        fail(
            "osworks-notepad-backend is not installed setgid osworks-notepad. Reinstall the osworks-notepad package.",
        );
    }

    // Make the real and saved group ids `osworks-notepad` too. Debian's /bin/sh (dash),
    // which the release's start script uses, drops a group that is only
    // effective, and the backend would then lose access to its own data.
    // SAFETY: plain libc call; gid is our current effective gid.
    if unsafe { libc::setresgid(gid, gid, gid) } != 0 {
        fail("could not take on the osworks-notepad group");
    }

    // New files (the database, its WAL and backups) are for the group only.
    // SAFETY: plain libc call.
    unsafe { libc::umask(0o007) };

    let mut command = Command::new(RELEASE);
    command
        .arg("start")
        .env_clear()
        .env("PATH", "/usr/bin:/bin")
        .env("HOME", HOME)
        .env("LANG", "C.UTF-8")
        .env("RELEASE_DISTRIBUTION", "none")
        .env("PHX_SERVER", "true")
        .current_dir("/");

    pass_on(&mut command, "ELIXIRKIT_PUBSUB", true, valid_pubsub_url);
    pass_on(&mut command, "NOTEPAD_LAUNCH_TOKEN", true, valid_token);
    pass_on(&mut command, "PORT", false, valid_port);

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
            "{name} is not set; start Notepad from its menu entry"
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

fn fail(message: &str) -> ! {
    eprintln!("osworks-notepad-backend: {message}");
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
    fn port_must_be_a_number() {
        assert!(valid_port("0"));
        assert!(valid_port("65535"));
        assert!(!valid_port("65536"));
        assert!(!valid_port("-1"));
        assert!(!valid_port(""));
    }
}
