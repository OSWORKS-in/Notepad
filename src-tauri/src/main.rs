//! The OSNotepad desktop window (Tauri v2 + ElixirKit).
//!
//! On start it:
//!
//! 1. opens an ElixirKit PubSub channel on 127.0.0.1 (random port);
//! 2. makes a one-time launch token (32 random bytes);
//! 3. starts the backend: in a release build on Linux through the setgid
//!    helper `osnotepad-backend`, on Windows and macOS the bundled release
//!    (`bin/notepad start`) directly, and in a debug build with
//!    `mix phx.server`;
//! 4. shows a "Starting…" page until the backend says "ready" with the port it
//!    listens on and our token (so no other program can redirect the window);
//! 5. opens `http://127.0.0.1:<port>/desktop/auth?t=<token>`.
//!
//! Closing the window first waits until the open note is saved (closing.rs).
//! Then it asks the backend to stop ("shutdown"), waits a few seconds, and only
//! then kills it.

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod closing;
mod folders;

use std::process::{Child, Command};
use std::sync::atomic::{AtomicBool, AtomicU16, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use serde::Deserialize;
use tauri::{AppHandle, Manager, RunEvent, Url, WebviewUrl, WebviewWindowBuilder, WindowEvent};
use tauri_plugin_dialog::{DialogExt, MessageDialogKind};

const WINDOW: &str = "main";
const STARTUP_TIMEOUT: Duration = Duration::from_secs(30);
const SHUTDOWN_GRACE: Duration = Duration::from_secs(5);

/// State shared by the window, the PubSub callback and the watcher thread.
struct Shell {
    pubsub: elixirkit::PubSub,
    token: String,
    backend: Mutex<Option<Child>>,
    /// The backend's port once it said "ready" (0 before).
    port: AtomicU16,
    stopping: AtomicBool,
    /// The user closed the window and the page is still saving.
    closing: AtomicBool,
}

#[derive(Deserialize)]
struct Ready {
    port: u16,
    token: String,
}

fn main() {
    // Draw pages with Skia on the CPU instead of through the GPU path. On the
    // target PC (4 GB, Xfce, no GPU driver to speak of) this lowers the web
    // process's memory by 20-45 MB and looks the same (NFR-05; see
    // docs/findings-report.md). Set before any thread starts, so WebKit's
    // child processes inherit it; a value already in the environment wins.
    #[cfg(target_os = "linux")]
    if std::env::var_os("WEBKIT_SKIA_ENABLE_CPU_RENDERING").is_none() {
        std::env::set_var("WEBKIT_SKIA_ENABLE_CPU_RENDERING", "1");
    }

    let pubsub =
        elixirkit::PubSub::listen("tcp://127.0.0.1:0").expect("cannot open the backend channel");

    let shell = Arc::new(Shell {
        pubsub,
        token: launch_token(),
        backend: Mutex::new(None),
        port: AtomicU16::new(0),
        stopping: AtomicBool::new(false),
        closing: AtomicBool::new(false),
    });

    let builder = tauri::Builder::default();
    #[cfg(target_os = "macos")]
    let builder = builder.menu(mac_menu).on_menu_event(|app, event| {
        if event.id() == QUIT {
            if let Some(window) = app.get_webview_window(WINDOW) {
                let _ = window.close();
            } else {
                app.exit(0);
            }
        }
    });

    let app = builder
        .plugin(tauri_plugin_dialog::init())
        .setup({
            let shell = shell.clone();
            move |app| {
                open_window(app.handle(), &shell)?;
                start_backend(app.handle(), &shell);
                Ok(())
            }
        })
        .build(tauri::generate_context!())
        .expect("error while building the OSNotepad window");

    app.run(move |_app, event| {
        if let RunEvent::Exit = event {
            stop_backend(&shell);
        }
    });
}

/// Opens the window on the local "Starting…" page. It may only ever show that
/// page or our own backend.
fn open_window(app: &AppHandle, shell: &Arc<Shell>) -> tauri::Result<()> {
    let allowed = shell.clone();

    let mut builder = WebviewWindowBuilder::new(app, WINDOW, WebviewUrl::App("index.html".into()))
        .title("OSNotepad")
        .inner_size(WIDTH, HEIGHT)
        .min_inner_size(MIN_WIDTH, MIN_HEIGHT)
        .visible(false)
        .on_navigation(move |url| allowed_url(url, allowed.port.load(Ordering::SeqCst)));
    if let Some(folder) = folders::window_data(app) {
        builder = builder.data_directory(folder);
    }
    let window = builder.build()?;

    // The window first gets a size that fits the screen, for when the user
    // restores it, and then opens maximized over the desktop's free area.
    if let Err(e) = fit_to_screen(&window) {
        eprintln!("osnotepad: could not fit the window to the screen: {e}");
    }
    window.maximize()?;
    scale_to_screen(&window);
    window.show()?;

    let this = window.clone();
    let shell = shell.clone();
    window.on_window_event(move |event| match event {
        // Moved to a screen with another scale: size the page for that screen.
        WindowEvent::ScaleFactorChanged { .. } => scale_to_screen(&this),
        WindowEvent::CloseRequested { api, .. } if closing::hold(&this, &shell) => {
            api.prevent_close();
        }
        _ => {}
    });

    // One window showing one live page needs no back/forward page cache and
    // only a small memory cache: tell WebKit it is a document viewer.
    #[cfg(target_os = "linux")]
    window.with_webview(|webview| {
        use webkit2gtk::{CacheModel, WebContextExt, WebViewExt};
        if let Some(context) = webview.inner().context() {
            context.set_cache_model(CacheModel::DocumentViewer);
        }
    })?;

    Ok(())
}

#[cfg(target_os = "macos")]
const QUIT: &str = "quit";

/// Tauri's own menu, but Quit (⌘Q) closes the window like its red button, so
/// that the open note is saved. The system's Quit ends the app at once.
#[cfg(target_os = "macos")]
fn mac_menu(app: &AppHandle) -> tauri::Result<tauri::menu::Menu<tauri::Wry>> {
    use tauri::menu::{Menu, MenuItem};

    let menu = Menu::default(app)?;
    let items = menu.items()?;
    if let Some(app_menu) = items.first().and_then(|item| item.as_submenu()) {
        // Quit is the last item of the first menu.
        if let Some(last) = app_menu.items()?.len().checked_sub(1) {
            app_menu.remove_at(last)?;
        }
        let name = format!("Quit {}", app.package_info().name);
        app_menu.append(&MenuItem::with_id(app, QUIT, name, true, Some("Cmd+Q"))?)?;
    }
    Ok(menu)
}

const WIDTH: f64 = 1180.0;
const HEIGHT: f64 = 780.0;
const MIN_WIDTH: f64 = 720.0;
const MIN_HEIGHT: f64 = 520.0;

/// Shrinks the window to fit the screen's free area, leaving room for the
/// title bar, so a 1366×768 laptop (or a 1280×800 one with a panel) shows the
/// editor's footer. Then centres it.
fn fit_to_screen(window: &tauri::WebviewWindow) -> tauri::Result<()> {
    let monitor = match window.current_monitor()? {
        Some(monitor) => Some(monitor),
        None => window.primary_monitor()?,
    };
    if let Some(monitor) = monitor {
        let area: tauri::LogicalSize<f64> =
            monitor.work_area().size.to_logical(monitor.scale_factor());
        let width = WIDTH.min(area.width - 16.0).max(MIN_WIDTH);
        let height = HEIGHT.min(area.height - 48.0).max(MIN_HEIGHT);
        window.set_size(tauri::LogicalSize::new(width, height))?;
    }
    window.center()
}

/// Zooms the page out a step on a small screen (a 14-inch laptop), so the
/// editor, its toolbar and the side panel fit as they do on a desktop.
fn scale_to_screen(window: &tauri::WebviewWindow) {
    let monitor = match window.current_monitor() {
        Ok(Some(monitor)) => Some(monitor),
        _ => window.primary_monitor().ok().flatten(),
    };
    if let Some(monitor) = monitor {
        let area = monitor.work_area().size.to_logical(monitor.scale_factor());
        if let Err(e) = window.set_zoom(zoom_for(area)) {
            eprintln!("osnotepad: could not scale the page: {e}");
        }
    }
}

/// The page zoom for a screen's free area in logical pixels: 1.0 from about
/// 1600×900 up, then down in steps of 0.05 to 0.8 (a 1366×768 screen).
fn zoom_for(area: tauri::LogicalSize<f64>) -> f64 {
    let fit = (area.width / 1600.0).min(area.height / 900.0);
    // The small allowance keeps 0.9 from being read as 0.8999….
    ((fit * 20.0 + 1e-9).floor() / 20.0).clamp(0.8, 1.0)
}

/// The window may show its bundled pages and the backend on our port.
fn allowed_url(url: &Url, port: u16) -> bool {
    match url.scheme() {
        "tauri" => true,
        "http" if url.host_str() == Some("tauri.localhost") => true,
        "http" => port != 0 && url.host_str() == Some("127.0.0.1") && url.port() == Some(port),
        _ => false,
    }
}

fn start_backend(app: &AppHandle, shell: &Arc<Shell>) {
    {
        let app = app.clone();
        let shell_ref = shell.clone();
        shell
            .pubsub
            .subscribe("ready", move |payload| on_ready(&app, &shell_ref, payload));
    }

    let mut command = backend_command(app);
    command
        .env("ELIXIRKIT_PUBSUB", shell.pubsub.url())
        .env("NOTEPAD_LAUNCH_TOKEN", &shell.token);

    match command.spawn() {
        Ok(child) => *shell.backend.lock().unwrap() = Some(child),
        Err(error) => {
            fail(
                app,
                shell,
                format!("The OSNotepad backend could not be started.\n\n{error}"),
            );
            return;
        }
    }

    let app = app.clone();
    let shell = shell.clone();
    thread::Builder::new()
        .name("backend-watch".into())
        .spawn(move || watch_backend(&app, &shell))
        .expect("cannot start the watcher thread");
}

/// The backend says it listens on `port`. Only believed when it also carries
/// our launch token: another local program could have reached our PubSub port
/// first, and must not be able to point the window at its own server.
fn on_ready(app: &AppHandle, shell: &Shell, payload: &[u8]) {
    let Ok(ready) = serde_json::from_slice::<Ready>(payload) else {
        eprintln!("osnotepad: ignored a malformed \"ready\" message");
        return;
    };

    if ready.port == 0 || !same_secret(ready.token.as_bytes(), shell.token.as_bytes()) {
        eprintln!("osnotepad: ignored a \"ready\" message without our launch token");
        return;
    }

    if shell
        .port
        .compare_exchange(0, ready.port, Ordering::SeqCst, Ordering::SeqCst)
        .is_err()
    {
        return;
    }

    let url = format!(
        "http://127.0.0.1:{}/desktop/auth?t={}",
        ready.port, shell.token
    );
    if let Some(window) = app.get_webview_window(WINDOW) {
        if let Err(error) = window.navigate(url.parse().expect("valid URL")) {
            eprintln!("osnotepad: could not open the app page: {error}");
        }
    }
}

/// Watches for the backend stopping on its own or never becoming ready.
fn watch_backend(app: &AppHandle, shell: &Shell) {
    let started = Instant::now();

    loop {
        thread::sleep(Duration::from_millis(250));

        if shell.stopping.load(Ordering::SeqCst) {
            return;
        }

        let status = {
            let mut guard = shell.backend.lock().unwrap();
            match guard.as_mut().map(Child::try_wait) {
                Some(Ok(Some(status))) => Some(status),
                _ => None,
            }
        };

        if let Some(status) = status {
            fail(
                app,
                shell,
                format!("The OSNotepad backend stopped unexpectedly ({status}).\n\nPlease start OSNotepad again."),
            );
            return;
        }

        if shell.port.load(Ordering::SeqCst) == 0 && started.elapsed() > STARTUP_TIMEOUT {
            fail(
                app,
                shell,
                format!(
                    "The OSNotepad backend did not start within {} seconds.\n\nPlease start OSNotepad again.",
                    STARTUP_TIMEOUT.as_secs()
                ),
            );
            return;
        }
    }
}

/// Shows an error and closes the app. Never called on the main thread with a
/// blocking dialog: the dialog runs on its own thread.
fn fail(app: &AppHandle, shell: &Shell, message: String) {
    eprintln!("osnotepad: {}", message.replace("\n\n", " "));
    if shell.stopping.swap(true, Ordering::SeqCst) {
        return;
    }
    kill_backend(shell);

    let app = app.clone();
    thread::spawn(move || {
        app.dialog()
            .message(message)
            .title("OSNotepad")
            .kind(MessageDialogKind::Error)
            .blocking_show();
        app.exit(1);
    });
}

/// Asks the backend to stop, then waits; kills it only if it does not.
fn stop_backend(shell: &Shell) {
    shell.stopping.store(true, Ordering::SeqCst);

    // Before "ready" the channel may not be connected and a broadcast would
    // wait for it forever.
    if shell.port.load(Ordering::SeqCst) != 0 {
        let _ = shell.pubsub.broadcast("shutdown", b"shutdown");
    }

    let deadline = Instant::now() + SHUTDOWN_GRACE;
    while Instant::now() < deadline {
        let mut guard = shell.backend.lock().unwrap();
        match guard.as_mut().map(Child::try_wait) {
            None | Some(Ok(Some(_))) | Some(Err(_)) => {
                *guard = None;
                return;
            }
            Some(Ok(None)) => {}
        }
        drop(guard);
        thread::sleep(Duration::from_millis(100));
    }

    kill_backend(shell);
}

fn kill_backend(shell: &Shell) {
    if let Some(mut child) = shell.backend.lock().unwrap().take() {
        // On Windows the child is cmd.exe running notepad.bat; killing it
        // alone would leave erl.exe running, so end the whole process tree.
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            let _ = Command::new("taskkill")
                .args(["/PID", &child.id().to_string(), "/T", "/F"])
                .creation_flags(CREATE_NO_WINDOW)
                .status();
        }
        let _ = child.kill();
        let _ = child.wait();
    }
}

/// Windows: start a console program without flashing a console window.
#[cfg(windows)]
const CREATE_NO_WINDOW: u32 = 0x0800_0000;

/// In a release build: the bundled release (on Linux through the setgid
/// helper). In a debug build (`cargo tauri dev`): `mix phx.server` in the
/// Phoenix project, using the developer's database.
fn backend_command(app: &AppHandle) -> Command {
    if cfg!(debug_assertions) {
        let mut command = elixirkit::mix("phx.server", &[]);
        command
            .current_dir(concat!(env!("CARGO_MANIFEST_DIR"), "/.."))
            .env("PORT", "0");
        command
    } else {
        release_command(app)
    }
}

/// Linux: the setgid helper installed next to the bundled release. It starts
/// the release with the `osnotepad` group, which alone can open the database.
#[cfg(target_os = "linux")]
fn release_command(app: &AppHandle) -> Command {
    let dir = app
        .path()
        .resource_dir()
        .unwrap_or_else(|_| "/usr/lib/osnotepad".into());
    let mut command = Command::new(dir.join("osnotepad-backend"));
    // The helper clears the environment itself; clear it here too so
    // nothing of ours leaks into its error messages.
    command.env_clear();
    command
}

/// Windows and macOS: the bundled release's `bin/notepad start` (on Windows
/// `bin\notepad.bat`, with no console window). The data folder is the shared
/// one the installer made: in ProgramData on Windows, in
/// `/Library/Application Support` on macOS (see config/runtime.exs,
/// docs/windows-build.md and docs/macos-build.md).
#[cfg(not(target_os = "linux"))]
fn release_command(app: &AppHandle) -> Command {
    let dir = app.path().resource_dir().unwrap_or_else(|_| {
        std::env::current_exe()
            .ok()
            .and_then(|exe| exe.parent().map(Into::into))
            .unwrap_or_default()
    });
    // The install folder is not writable for a normal user, so anything the
    // release writes at run time goes to the user's temp. A crash dump is never
    // written: it would hold the text of notes, and stay there for good.
    let temp = std::env::temp_dir();
    let mut command = elixirkit::release(dir.join("rel"), "notepad");
    command
        .env("PHX_SERVER", "true")
        .env("RELEASE_DISTRIBUTION", "none")
        // Unused without distribution, but the script reads a file for it
        // when unset; a fresh random value is simpler and never shared.
        .env("RELEASE_COOKIE", launch_token())
        .env("RELEASE_TMP", &temp)
        .env("ERL_CRASH_DUMP_SECONDS", "0")
        .current_dir(&temp);

    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        command.creation_flags(CREATE_NO_WINDOW);
    }

    // An app opened from the Finder gets no LANG; without one the VM warns
    // that it runs with latin1 as its default encoding.
    #[cfg(target_os = "macos")]
    if std::env::var_os("LANG").is_none() {
        command.env("LANG", "en_US.UTF-8");
    }

    command
}

/// 32 random bytes from the OS, as 64 lowercase hex characters.
fn launch_token() -> String {
    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes).expect("the OS random number generator failed");
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Compares two secrets in time that does not depend on where they differ.
fn same_secret(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn launch_token_is_64_hex_characters_and_random() {
        let a = launch_token();
        assert_eq!(a.len(), 64);
        assert!(a
            .bytes()
            .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase()));
        assert_ne!(a, launch_token());
    }

    #[test]
    fn secrets_compare_by_content() {
        assert!(same_secret(b"abc", b"abc"));
        assert!(!same_secret(b"abc", b"abd"));
        assert!(!same_secret(b"abc", b"abcd"));
    }

    #[test]
    fn page_zooms_out_on_small_screens() {
        let zoom = |w: f64, h: f64| zoom_for(tauri::LogicalSize::new(w, h));
        assert_eq!(zoom(2560.0, 1400.0), 1.0);
        assert_eq!(zoom(1920.0, 1040.0), 1.0);
        assert_eq!(zoom(1600.0, 900.0), 1.0);
        // 1920×1080 at 125 % with a 36 px panel.
        assert_eq!(zoom(1536.0, 828.0), 0.9);
        assert_eq!(zoom(1440.0, 870.0), 0.9);
        assert_eq!(zoom(1366.0, 740.0), 0.8);
        assert_eq!(zoom(1024.0, 600.0), 0.8);
    }

    #[test]
    fn window_stays_on_its_own_pages() {
        let url = |s: &str| Url::parse(s).unwrap();
        assert!(allowed_url(&url("tauri://localhost/index.html"), 0));
        assert!(!allowed_url(&url("http://127.0.0.1:4100/"), 0));
        assert!(allowed_url(&url("http://127.0.0.1:4100/notes"), 4100));
        assert!(!allowed_url(&url("http://127.0.0.1:4101/"), 4100));
        assert!(!allowed_url(&url("http://localhost:4100/"), 4100));
        assert!(!allowed_url(&url("https://example.com/"), 4100));
        assert!(!allowed_url(&url("file:///etc/passwd"), 4100));
    }
}
