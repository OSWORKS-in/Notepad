//! `notepad-poc-backend`: starts the Notepad backend with the `notepad` group
//! on Linux. See `unix.rs`.
//!
//! Windows has no setgid: there the desktop window starts the Elixir release
//! itself, and this program only says so if it is run.

#[cfg(unix)]
mod unix;

#[cfg(unix)]
fn main() {
    unix::main()
}

#[cfg(not(unix))]
fn main() {
    eprintln!(
        "notepad-poc-backend is only used on Linux; start Notepad from its Start menu entry."
    );
    std::process::exit(1)
}
