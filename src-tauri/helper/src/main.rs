//! `notepad-poc-backend`: starts the Notepad backend with the `notepad` group
//! on Linux. See `unix.rs`.
//!
//! Only Linux uses it. On Windows and macOS the desktop window starts the
//! Elixir release itself, and this program only says so if it is run. (It
//! needs `setresgid`, which macOS does not have.)

#[cfg(target_os = "linux")]
mod unix;

#[cfg(target_os = "linux")]
fn main() {
    unix::main()
}

#[cfg(not(target_os = "linux"))]
fn main() {
    eprintln!("notepad-poc-backend is only used on Linux; start Notepad from its app icon.");
    std::process::exit(1)
}
