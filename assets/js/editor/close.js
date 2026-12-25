// Closing the desktop window. The window (src-tauri/src/main.rs) holds the
// close and asks this page, a few times a second, how far it is:
//
//   "saving"  the open note is being saved: ask again
//   "ask"     it can't be saved, and the user is asked what to do: ask again
//   "stay"    the user keeps editing: the window stays open
//   "close"   nothing is left to save, or the user closes without saving
//
// The page only answers. It gets no new right to act on the window.

let editor = null
let answer = "close"

// The open editor (one at a time) registers itself.
export function watchClose(hook) {
  editor = hook
}

export function forgetClose(hook) {
  if (editor !== hook) return
  editor = null
  // It went away in the middle of a close: nothing is left to wait for.
  if (answer !== "stay") answer = "close"
}

// The first question of a close is asked with `true`, the next ones without.
window.osnotepadClose = start => {
  if (start) {
    answer = "close"
    if (editor) {
      answer = "saving"
      editor.closing(next => { answer = next })
    }
  }
  return answer
}
