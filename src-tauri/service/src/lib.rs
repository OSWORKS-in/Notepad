//! `osnotepad-service`: on Windows, the only program that can open OSNotepad's
//! data folder, `%ProgramData%\OSNotepad`.
//!
//! The database holds every user's notes (NFR-06), and Windows has no setgid
//! programs like the Linux helper (src-tauri/helper). So a small service runs
//! under an account of its own, `NT SERVICE\OSNotepad`. Only that account,
//! Windows itself and administrators can open the folder (folder.rs).
//!
//! The desktop window runs as the person at the PC. It asks the service, through
//! a named pipe (client.rs), for a backend of its own. The service (server.rs):
//!
//! * learns from Windows who is asking, not from the window;
//! * starts one backend (the bundled Elixir release) for that window, under the
//!   service's account and with a clean environment (backend.rs);
//! * stops that backend when the window goes away.
//!
//! The service trusts nothing it is given: the request holds two values, each of
//! an exact shape (protocol.rs), and every path is fixed. It is not an
//! administrator, and gives up every privilege it does not need (setup.rs).
//!
//! The backend cannot open the person's own folders. Backups and exports are
//! handed over through a folder that only that person can reach
//! (`handover\<random>`, see backend.rs), and the window copies them.

pub mod protocol;

#[cfg(windows)]
mod backend;
#[cfg(windows)]
pub mod client;
#[cfg(windows)]
mod folder;
#[cfg(windows)]
mod server;
#[cfg(windows)]
pub mod service;
#[cfg(windows)]
pub mod setup;
#[cfg(windows)]
mod win;
