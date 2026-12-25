//! The program of the Windows service. See lib.rs.
//!
//! Windows runs it with `run`. The installer runs `install` and `remove`, as an
//! administrator (packaging/windows/hooks.nsh).

#[cfg(windows)]
fn main() {
    use osnotepad_service::{service, setup};

    let result = match std::env::args().nth(1).as_deref() {
        Some("run") => service::run(),
        Some("install") => setup::install(),
        Some("stop") => setup::stop(),
        Some("remove") => setup::remove(),
        _ => Err("This program belongs to OSNotepad. Start OSNotepad from the Start menu.".into()),
    };
    if let Err(message) = result {
        eprintln!("osnotepad-service: {message}");
        std::process::exit(1);
    }
}

#[cfg(not(windows))]
fn main() {
    eprintln!("osnotepad-service is only used on Windows.");
    std::process::exit(1);
}
