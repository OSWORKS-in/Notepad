//! The backend, as the window sees it: started, watched and ended here.
//!
//! * Linux and macOS: the setgid helper `osnotepad-backend`, installed next to the
//!   bundled release. It starts the release with the group that alone can open the
//!   data folder (helper/src/unix.rs).
//! * Windows: the OSNotepad service starts the release under its own account, which
//!   alone can open the data folder (service/src/lib.rs). The window holds a
//!   connection to the service, and the backend lives as long as that is open.
//! * A debug build (`cargo tauri dev`): `mix phx.server` in the Phoenix project,
//!   using the developer's database.

use std::process::{Child, Command};

#[cfg(windows)]
use osnotepad_service::{client::Connection, protocol::Request};
use tauri::AppHandle;

pub enum Backend {
    Child(Child),
    #[cfg(windows)]
    Service(Connection),
}

impl Backend {
    /// Starts the backend, which then connects to `pubsub_url` and proves itself
    /// with `token`. On Windows this waits for the service, so it must not be
    /// called on the main thread.
    pub fn start(app: &AppHandle, pubsub_url: String, token: &str) -> Result<Backend, String> {
        #[cfg(windows)]
        if !cfg!(debug_assertions) {
            let _ = app;
            let request = Request {
                pubsub_url,
                token: token.into(),
            };
            return Connection::open(&request, crate::STARTUP_TIMEOUT).map(Backend::Service);
        }

        command(app)
            .env("ELIXIRKIT_PUBSUB", pubsub_url)
            .env("NOTEPAD_LAUNCH_TOKEN", token)
            .spawn()
            .map(Backend::Child)
            .map_err(|e| e.to_string())
    }

    /// How the backend ended, or `None` while it runs.
    pub fn ended(&mut self) -> Option<String> {
        match self {
            Backend::Child(child) => match child.try_wait() {
                Ok(None) => None,
                Ok(Some(status)) => Some(status.to_string()),
                Err(e) => Some(e.to_string()),
            },
            #[cfg(windows)]
            Backend::Service(connection) => {
                (!connection.is_open()).then(|| "the service closed it".into())
            }
        }
    }

    /// Ends the backend at once.
    pub fn kill(self) {
        match self {
            Backend::Child(mut child) => {
                // On Windows the child is cmd.exe; killing it alone would leave
                // erl.exe running, so end the whole process tree.
                #[cfg(windows)]
                {
                    use std::os::windows::process::CommandExt;
                    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
                    let _ = Command::new("taskkill")
                        .args(["/PID", &child.id().to_string(), "/T", "/F"])
                        .creation_flags(CREATE_NO_WINDOW)
                        .status();
                }
                let _ = child.kill();
                let _ = child.wait();
            }
            // The service ends every program of the backend when this closes.
            #[cfg(windows)]
            Backend::Service(connection) => drop(connection),
        }
    }
}

#[cfg_attr(windows, allow(unused_variables))]
fn command(app: &AppHandle) -> Command {
    #[cfg(unix)]
    if !cfg!(debug_assertions) {
        use tauri::Manager;
        let dir = app.path().resource_dir().unwrap_or_else(|_| {
            if cfg!(target_os = "macos") {
                "/Applications/OSNotepad.app/Contents/Resources".into()
            } else {
                "/usr/lib/osnotepad".into()
            }
        });
        let mut command = Command::new(dir.join("osnotepad-backend"));
        // The helper clears the environment itself; clear it here too so
        // nothing of ours leaks into its error messages.
        command.env_clear();
        return command;
    }

    let mut command = elixirkit::mix("phx.server", &[]);
    command
        .current_dir(concat!(env!("CARGO_MANIFEST_DIR"), "/.."))
        .env("PORT", "0");
    command
}
