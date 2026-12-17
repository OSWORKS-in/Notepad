// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/notepad"
import topbar from "../vendor/topbar"
import RichEditor from "./editor/hook"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  // Read at every join, so a live navigation back to the notes screen sees
  // the side panel as the user last left it. No cookie (a new install, or
  // just signed in: sign-in clears it) means closed.
  params: () => ({
    _csrf_token: csrfToken,
    panel: (document.cookie.match(/(?:^|; )np_panel=(open|closed)/) || [])[1] || "closed",
  }),
  hooks: {...colocatedHooks, RichEditor},
  dom: {
    // A password the user chose to show stays shown when LiveView updates
    // the form (the server always renders type="password").
    onBeforeElUpdated(from, to) {
      if (from.dataset && from.dataset.revealed === "true" && from.tagName === "INPUT") {
        to.setAttribute("type", "text")
        to.dataset.revealed = "true"
      }
      if (from.dataset && from.dataset.reveal && from.getAttribute("aria-pressed") === "true") {
        to.setAttribute("aria-pressed", "true")
        to.setAttribute("aria-label", "Hide password")
        to.setAttribute("title", "Hide password")
      }
    },
  },
})

// The eye button on every password box (core_components input/1): shows or
// hides what was typed. One listener for the whole page, so it also works on
// the sign-in and set-up pages, which are not LiveViews.
document.addEventListener("click", e => {
  const button = e.target.closest("[data-reveal]")
  if (!button) return
  const input = document.getElementById(button.dataset.reveal)
  if (!input) return
  const show = input.type === "password"
  input.type = show ? "text" : "password"
  input.dataset.revealed = show ? "true" : "false"
  const label = show ? "Hide password" : "Show password"
  button.setAttribute("aria-pressed", show ? "true" : "false")
  button.setAttribute("aria-label", label)
  button.setAttribute("title", label)
  // Keep typing where the user was.
  const end = input.value.length
  input.focus()
  try { input.setSelectionRange(end, end) } catch (_) {}
})

// The Print button on the Terms and Privacy pages.
document.addEventListener("click", e => {
  if (e.target.closest("[data-print]")) window.print()
})

// Terms and Privacy: the "On this page" list marks the section being read.
function watchDocSections() {
  const links = document.querySelectorAll("[data-toc-link]")
  if (links.length === 0 || !("IntersectionObserver" in window)) return
  const mark = id => links.forEach(a => {
    if (a.dataset.tocLink === id) a.setAttribute("aria-current", "true")
    else a.removeAttribute("aria-current")
  })
  const visible = new Map()
  // A section opened from the list (or the address) stays marked until the
  // reader scrolls on their own: near the end of the page it cannot reach the
  // top, and the section above it would otherwise take the mark.
  let pinned = location.hash.slice(1) || null
  const unpin = () => { pinned = null }
  ;["wheel", "touchmove", "keydown"].forEach(type =>
    window.addEventListener(type, unpin, { passive: true }))
  if (pinned) mark(pinned)
  const observer = new IntersectionObserver(entries => {
    entries.forEach(entry => {
      if (entry.isIntersecting) visible.set(entry.target.id, entry.target.offsetTop)
      else visible.delete(entry.target.id)
    })
    if (pinned || visible.size === 0) return
    const [first] = [...visible.entries()].sort((a, b) => a[1] - b[1])
    mark(first[0])
  }, { rootMargin: "-72px 0px -55% 0px" })
  new Set([...links].map(a => a.dataset.tocLink)).forEach(id => {
    const section = document.getElementById(id)
    if (section) observer.observe(section)
  })
  // A contents link on a narrow window also closes the list it is in.
  links.forEach(a => a.addEventListener("click", () => {
    pinned = a.dataset.tocLink
    mark(pinned)
    const details = a.closest("details")
    if (details) details.open = false
  }))
}

if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", watchDocSections)
} else {
  watchDocSections()
}

// A shown password is hidden again before its form is sent, so the browser
// never offers to remember it as plain text.
document.addEventListener("submit", e => {
  for (const input of e.target.querySelectorAll("input[data-revealed='true']")) {
    input.type = "password"
    input.dataset.revealed = "false"
  }
  for (const button of e.target.querySelectorAll("[data-reveal][aria-pressed='true']")) {
    button.setAttribute("aria-pressed", "false")
    button.setAttribute("aria-label", "Show password")
    button.setAttribute("title", "Show password")
  }
}, true)

// Show progress bar on live navigation and form submits, in the brand colour.
const brand = getComputedStyle(document.documentElement).getPropertyValue("--color-brand").trim()
topbar.config({barColors: {0: brand || "#3550c8"}, shadowColor: "rgba(0, 0, 0, .15)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// Theme switch (sidebar): light, dark or system. The server reads the same
// cookie (NotepadWeb.Plugs.Theme) so the next page load starts in the right
// colours. "system" follows the desktop through `color-scheme: light dark`.
window.addEventListener("notepad:set-theme", e => {
  const theme = ["light", "dark", "system"].includes(e.detail?.theme) ? e.detail.theme : "system"
  const root = document.documentElement
  root.dataset.theme = theme
  root.classList.toggle("dark", theme === "dark")
  document.cookie = `np_theme=${theme}; path=/; max-age=31536000; samesite=lax`
})

// The note side panel (#panel-toggle): the server draws it open or closed;
// it starts closed, and once the user opens it the choice is kept in a
// cookie so moving to another note shows it the same way (NotepadWeb.Plugs.Theme
// copies it into the session). Signing in or out clears the cookie.
window.addEventListener("notepad:toggle-panel", () => {
  const screen = document.getElementById("notes-screen")
  const open = screen ? screen.dataset.panel !== "open" : true
  document.cookie = `np_panel=${open ? "open" : "closed"}; path=/; max-age=31536000; samesite=lax`
})

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}

