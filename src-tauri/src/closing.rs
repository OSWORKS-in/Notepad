//! Closing the window without losing text.
//!
//! The close is held while the page saves the open note. The page answers in
//! `window.osnotepadClose` (assets/js/editor/close.js); it is only asked, and
//! gets no command it could call. When the text can't be saved, the page asks
//! the user. A page that does not answer never keeps the window open.

use std::sync::atomic::Ordering;
use std::sync::{mpsc, Arc};
use std::thread;
use std::time::{Duration, Instant};

use tauri::WebviewWindow;

use crate::Shell;

const ANSWER_TIMEOUT: Duration = Duration::from_secs(5);
/// The page itself stops waiting for a save after 8 seconds and asks the user.
const SAVE_TIMEOUT: Duration = Duration::from_secs(15);

/// How far the page is.
#[derive(Debug, PartialEq)]
enum Page {
    Saving,
    Asking,
    Stays,
    /// Saved, nothing to save, or closing without saving. Also a page of ours
    /// with no editor script (the "Starting…" page), and no usable answer.
    Done,
}

/// The user closes the window. Returns whether the close has to wait; the
/// window then closes by itself when the page is done.
pub fn hold(window: &WebviewWindow, shell: &Arc<Shell>) -> bool {
    // Our page is not open yet, or the backend is gone: nothing can be saved.
    if shell.port.load(Ordering::SeqCst) == 0 || shell.stopping.load(Ordering::SeqCst) {
        return false;
    }
    // Already on its way: another click on the button changes nothing.
    if shell.closing.swap(true, Ordering::SeqCst) {
        return true;
    }

    let waiting = (window.clone(), shell.clone());
    let started = thread::Builder::new()
        .name("close-wait".into())
        .spawn(move || wait_for_page(&waiting.0, &waiting.1));
    started.is_ok()
}

fn wait_for_page(window: &WebviewWindow, shell: &Shell) {
    let started = Instant::now();
    let mut asked = false;
    let mut page = ask(window, true);

    loop {
        match page {
            Page::Saving if started.elapsed() > SAVE_TIMEOUT => break,
            Page::Saving => thread::sleep(Duration::from_millis(100)),
            Page::Asking => {
                // The user has to see the question, also when the window was
                // closed from the taskbar.
                if !asked {
                    asked = true;
                    let _ = window.unminimize();
                    let _ = window.set_focus();
                }
                thread::sleep(Duration::from_millis(250));
            }
            Page::Stays => {
                shell.closing.store(false, Ordering::SeqCst);
                return;
            }
            Page::Done => break,
        }
        page = ask(window, false);
    }

    if let Err(error) = window.destroy() {
        eprintln!("osnotepad: could not close the window: {error}");
        shell.closing.store(false, Ordering::SeqCst);
    }
}

/// Asks the page once. `start` begins a new close.
fn ask(window: &WebviewWindow, start: bool) -> Page {
    let script = format!(
        "typeof window.osnotepadClose === 'function' ? window.osnotepadClose({start}) : 'close'"
    );
    let (sender, receiver) = mpsc::channel();
    let asked = window.eval_with_callback(script, move |answer| {
        let _ = sender.send(answer);
    });

    match asked.map(|()| receiver.recv_timeout(ANSWER_TIMEOUT)) {
        Ok(Ok(answer)) => read(&answer),
        _ => {
            eprintln!("osnotepad: the page did not answer; closing the window");
            Page::Done
        }
    }
}

/// The answer comes as JSON text, `"saving"` with its quotes.
fn read(answer: &str) -> Page {
    match serde_json::from_str::<String>(answer).as_deref() {
        Ok("saving") => Page::Saving,
        Ok("ask") => Page::Asking,
        Ok("stay") => Page::Stays,
        _ => Page::Done,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_pages_answer() {
        assert_eq!(read(r#""saving""#), Page::Saving);
        assert_eq!(read(r#""ask""#), Page::Asking);
        assert_eq!(read(r#""stay""#), Page::Stays);
        assert_eq!(read(r#""close""#), Page::Done);
    }

    #[test]
    fn an_unusable_answer_never_keeps_the_window_open() {
        for answer in ["", "null", "undefined", "saving", "{}", r#""later""#] {
            assert_eq!(read(answer), Page::Done, "{answer}");
        }
    }
}
