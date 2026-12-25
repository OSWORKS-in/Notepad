//! `osnotepad-backend`: starts the OSNotepad backend with OSNotepad's own group on
//! Linux and macOS. See `unix.rs`.
//!
//! Windows has no such programs. There the OSNotepad service starts the backend
//! (../../service), and this program only says so if it is run.

#[cfg(unix)]
mod unix;

#[cfg(unix)]
fn main() {
    unix::main()
}

#[cfg(not(unix))]
fn main() {
    eprintln!("osnotepad-backend is not used on Windows; start OSNotepad from the Start menu.");
    std::process::exit(1)
}
