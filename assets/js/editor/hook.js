// The note editor (FR-06): a rich-text box, its toolbar, the "/" menu and
// autosave. Registered in app.js as the RichEditor hook.
//
// The editor is the browser's own contenteditable. What the user writes is
// read back into the note's JSON document (serialize.js) and sent to the
// server a moment after typing stops; the server checks it
// (Notepad.Notes.Content) and keeps the plain text for search and export.
//
// Saving: 1.2 s after the last change, at once on Ctrl/⌘-S, when the editor
// loses focus, when the window is hidden, and before going to another page or
// closing the window (both wait for the save). A note needs no title: a new
// one is then called "Untitled note", and an older one keeps its last title.
// Only an empty new note is not saved.
//
// The server owns the note's lock version, so this code never sends one.

import {serialize} from "./serialize"
import {renderBlocks} from "./render"
import {FONTS, FONT_LABELS, escapeHTML, fontChoice} from "./schema"
import {forgetClose, watchClose} from "./close"

const SAVE_DELAY = 1200
const REPLY_TIMEOUT = 10000
const RETRY_DELAY = 4000
// When the app answers "try again" (database busy, history not written) or
// does not answer at all, each new try waits longer, up to the last delay.
const RETRY_DELAYS = [RETRY_DELAY, 8000, 15000]
// Closing the window waits this long for the save, then asks the user.
const CLOSE_TIMEOUT = 8000
const UNDO_LIMIT = 100
const TYPING_BURST = 700
const MAX_INDENT = 6

// A colour no one picks: applied first, then removed, to clear a colour or
// font from exactly the selected text.
const SENTINEL = "#010203"
const SENTINEL_RGB = "rgb(1, 2, 3)"
const SENTINEL_FONT = "np-reset"

const TOP_BLOCKS = "p,h1,h2,h3,h4,h5,h6,blockquote,pre,ul,ol,table,hr,img,div"
const TEXT_BLOCKS = "p,h1,h2,h3,h4,h5,h6,pre,li,td,th,div"

const BLOCK_LABELS = {
  p: "Normal text", h1: "Heading 1", h2: "Heading 2", h3: "Heading 3",
  blockquote: "Quote", pre: "Code block",
}

const SLASH_ITEMS = [
  {cmd: "block", value: "p", label: "Text", hint: "Plain paragraph", icon: "T", keys: "text paragraph normal"},
  {cmd: "block", value: "h1", label: "Heading 1", hint: "Big section heading", icon: "H1", keys: "heading title h1"},
  {cmd: "block", value: "h2", label: "Heading 2", hint: "Medium heading", icon: "H2", keys: "heading subtitle h2"},
  {cmd: "block", value: "h3", label: "Heading 3", hint: "Small heading", icon: "H3", keys: "heading h3"},
  {cmd: "ul", label: "Bulleted list", hint: "A simple list", icon: "•", keys: "bullet list unordered ul"},
  {cmd: "ol", label: "Numbered list", hint: "A list with numbers", icon: "1.", keys: "number ordered list ol"},
  {cmd: "task", label: "Checklist", hint: "Track tasks with checkboxes", icon: "☑", keys: "todo task check checkbox list"},
  {cmd: "block", value: "blockquote", label: "Quote", hint: "Enter twice to leave it", icon: "❝", keys: "quote blockquote citation"},
  {cmd: "block", value: "pre", label: "Code block", hint: "Enter twice to leave it", icon: "</>", keys: "code pre snippet"},
  {cmd: "table", label: "Table", hint: "3 × 3 grid", icon: "▦", keys: "table grid"},
  {cmd: "image", label: "Image", hint: "PNG, JPEG, GIF or WebP, up to 5 MB", icon: "🖼", keys: "image picture photo upload"},
  {cmd: "hr", label: "Divider", hint: "A line between sections", icon: "—", keys: "divider line rule hr separator"},
]

export default {

  mounted() {
    this.content = this.el.querySelector("[data-rt-content]")
    this.toolbar = this.el.querySelector("[data-rt-toolbar]")
    this.slash = this.el.querySelector("[data-rt-slash]")
    this.title = this.el.querySelector("#note_title")
    this.counter = this.el.querySelector("[data-title-count]")
    this.key = this.el.dataset.key
    this.noteId = this.el.dataset.noteId || null

    this.undoStack = []
    this.redoStack = []
    this.burst = null
    this.lastRange = null
    this.saveTimer = null
    this.inFlight = null
    this.conflict = false
    this.offline = false
    this.waiters = []
    this.menu = null
    this.slashState = null

    try {
      document.execCommand("defaultParagraphSeparator", false, "p")
      document.execCommand("styleWithCSS", false, false)
    } catch (_) {}

    this.ensureParagraph()
    this.markEmpty()
    this.savedJSON = this.payloadJSON()
    this.countTitle()
    this.showIdle()
    this.syncToolbar()
    this.updateImageButton()

    this.buildTableBar()
    this.bindToolbar()
    this.bindContent()
    this.bindFields()
    this.bindWindow()
    watchClose(this)

    if (this.el.dataset.focus === "title") {
      requestAnimationFrame(() => this.title && this.title.focus())
    }
  },

  updated() {
    const id = this.el.dataset.noteId || null
    if (id !== this.noteId) {
      this.noteId = id
      this.updateImageButton()
    }
  },

  disconnected() {
    this.offline = true
    if (this.isDirty() || this.inFlight) this.setStatus("offline", "Offline – will save when back")
  },

  reconnected() {
    this.offline = false
    if (this.isDirty()) this.save()
    else if (!this.inFlight) this.showIdle()
  },

  destroyed() {
    forgetClose(this)
    clearTimeout(this.saveTimer)
    clearTimeout(this.retryTimer)
    for (const [target, type, fn, opts] of this.listeners || []) {
      target.removeEventListener(type, fn, opts)
    }
    this.closeMenus()
    this.closeSlash()
    this.closeLeaveDialog()
    if (this.tableBar) this.tableBar.remove()
    if (this.titleSize) this.titleSize.disconnect()
    this.waiters.forEach(w => w(false))
  },

  listen(target, type, fn, opts) {
    this.listeners = this.listeners || []
    target.addEventListener(type, fn, opts)
    this.listeners.push([target, type, fn, opts])
  },

  bindToolbar() {
    // Clicking a button must not take the selection out of the text.
    this.listen(this.toolbar, "mousedown", e => {
      if (e.target.closest("button")) e.preventDefault()
    })

    this.listen(this.toolbar, "click", e => {
      const button = e.target.closest("button")
      if (!button || button.disabled) return
      if (button.dataset.menu) {
        this.toggleMenu(button)
        return
      }
      if (button.dataset.cmd) {
        this.closeMenus()
        this.run(button.dataset.cmd, button.dataset.value)
      }
    })

    // Arrow keys move between the toolbar buttons (one tab stop).
    this.listen(this.toolbar, "keydown", e => {
      if (e.key === "Escape") {
        this.closeMenus()
        this.focusContent()
        return
      }
      if (e.key !== "ArrowRight" && e.key !== "ArrowLeft") return
      if (e.target.closest("[data-rt-menu]")) return
      const buttons = [...this.toolbar.querySelectorAll(":scope > .rt-group > button, :scope > .rt-group > .rt-menu-wrap > button")]
        .filter(b => !b.disabled && b.offsetParent !== null)
      const i = buttons.indexOf(e.target.closest("button"))
      if (i < 0) return
      e.preventDefault()
      const next = buttons[(i + (e.key === "ArrowRight" ? 1 : -1) + buttons.length) % buttons.length]
      next.focus()
    })

    this.listen(document, "mousedown", e => {
      if (this.menu && !e.target.closest(".rt-menu-wrap")) this.closeMenus()
      if (this.slashState && !e.target.closest("[data-rt-slash]")) this.closeSlash()
    })
  },

  bindContent() {
    const c = this.content

    this.listen(c, "beforeinput", e => {
      if (e.inputType === "historyUndo") {
        e.preventDefault()
        this.undo()
        return
      }
      if (e.inputType === "historyRedo") {
        e.preventDefault()
        this.redo()
        return
      }
      this.recordTyping()
    })

    this.listen(c, "input", e => {
      this.tidyDom()
      if (e.inputType === "insertParagraph") this.freshTaskItem()
      this.changed()
      if (e.inputType && e.inputType.startsWith("insert")) this.checkSlash()
      else if (this.slashState) this.checkSlash()
    })

    this.listen(c, "keydown", e => this.onKeydown(e))
    this.listen(c, "click", e => this.onContentClick(e))
    this.listen(c, "paste", e => this.onPaste(e))
    this.listen(c, "dragstart", () => { this.dragging = true })
    this.listen(c, "dragend", () => { this.dragging = false })
    this.listen(c, "drop", e => this.onDrop(e))

    this.listen(document, "selectionchange", () => {
      const range = this.currentRange()
      if (range) {
        this.lastRange = range.cloneRange()
        this.syncToolbar()
        this.markHint()
        if (this.picked && !this.pickedAt(range)) this.unpickTable()
      }
      this.placeTableBar()
    })
    this.listen(window, "resize", () => this.placeTableBar())
    this.listen(document, "scroll", () => this.placeTableBar(), true)

    // Leaving the editor (title, text and toolbar) saves at once.
    this.listen(this.el, "focusout", e => {
      if (e.relatedTarget && this.el.contains(e.relatedTarget)) return
      if (this.isDirty()) this.save()
    })
  },

  bindFields() {
    const form = this.el.querySelector("#note-form")
    if (form) this.listen(form, "submit", e => e.preventDefault())

    const title = this.title
    if (!title) return

    this.listen(title, "input", () => {
      this.oneLineTitle()
      this.sizeTitle()
      this.countTitle()
      this.changed()
    })
    this.listen(title, "keydown", e => {
      const atEnd = title.selectionStart === title.value.length
      if (e.key === "Enter" || (e.key === "ArrowDown" && atEnd)) {
        e.preventDefault()
        this.focusContent(true)
      }
    })

    // The title wraps, so its height follows the width it has.
    let width = null
    this.titleSize = new ResizeObserver(() => {
      if (title.clientWidth === width) return
      width = title.clientWidth
      this.sizeTitle()
    })
    this.titleSize.observe(title)
  },

  bindWindow() {
    this.listen(window, "keydown", e => {
      const mod = e.ctrlKey || e.metaKey
      if (mod && !e.altKey && e.key.toLowerCase() === "s") {
        e.preventDefault()
        this.save()
      }
    })

    this.listen(document, "visibilitychange", () => {
      if (document.visibilityState === "hidden" && this.isDirty()) this.save()
    })

    this.listen(window, "beforeunload", () => {
      if (this.isDirty()) this.save()
    })

    // Going to another page (a link, Back or Forward) waits for the save.
    this.listen(window, "phx:before-navigate", e => {
      if (this.bypass) return
      const target = new URL(e.detail.href, window.location.href)
      const here = target.pathname === window.location.pathname
      // The same note with another list order or page: nothing to wait for.
      // But a new note is given its own address by its first save, so that
      // save has to finish first.
      if (here && (this.noteId || this.isBlank())) return
      if (!this.isDirty() && !this.inFlight) return
      e.preventDefault()
      this.leave(e.detail, here && target.search !== window.location.search)
    })

    // The server asks to save again (after "Keep mine" on a conflict).
    this.handleEvent("editor:resave", ({key}) => {
      if (key !== this.key) return
      this.conflict = false
      this.savedJSON = null
      this.save()
    })

    this.handleEvent("editor:insert-image", ({key, src, alt}) => {
      if (key !== this.key) return
      this.insertImage(src, alt)
    })

    this.handleEvent("editor:upload-failed", ({key}) => {
      if (key !== this.key) return
      if (this.isDirty()) this.setStatus("pending", "Saving…")
      else this.showIdle()
    })

    // The side panel's outline scrolls the text.
    this.listen(document, "click", e => {
      const heading = e.target.closest("[data-outline-index]")
      if (heading) {
        e.preventDefault()
        const all = this.content.querySelectorAll("h1, h2, h3")
        this.reveal(all[Number(heading.dataset.outlineIndex)])
      }
    })
  },

  payload() {
    return {
      key: this.key,
      title: this.title ? this.title.value : "",
      content: serialize(this.content),
    }
  },

  payloadJSON() {
    const p = this.payload()
    return JSON.stringify([p.title, p.content])
  },

  isDirty() {
    return this.payloadJSON() !== this.savedJSON
  },

  hasTitle() {
    return !!this.title && this.title.value.trim() !== ""
  },

  // A new note with nothing in it. The server has the same rule.
  isBlank() {
    return !this.noteId && !this.inFlight && !this.hasTitle() &&
      this.content.textContent.trim() === "" && !this.content.querySelector("img, table, hr")
  },

  changed() {
    this.markEmpty()
    clearTimeout(this.saveTimer)
    if (this.conflict) return
    if (this.isBlank()) return this.showIdle()
    this.setStatus("pending", "Saving…")
    this.saveTimer = setTimeout(() => this.save(), SAVE_DELAY)
  },

  // Sends the note now. Resolves true once what was typed is saved.
  save() {
    clearTimeout(this.saveTimer)
    clearTimeout(this.retryTimer)

    if (this.conflict) return Promise.resolve(false)
    if (!this.isDirty()) {
      if (!this.inFlight) this.showIdle()
      return this.inFlight || Promise.resolve(true)
    }
    if (this.isBlank()) {
      this.showIdle()
      return Promise.resolve(true)
    }
    if (this.inFlight) {
      // One save at a time; the next one starts when this one returns.
      this.again = true
      return new Promise(resolve => this.waiters.push(resolve))
    }

    const payload = this.payload()
    const sent = JSON.stringify([payload.title, payload.content])
    this.setStatus("saving", "Saving…")

    this.inFlight = new Promise(resolve => {
      let done = false
      const finish = (reply) => {
        if (done) return
        done = true
        clearTimeout(timer)
        resolve(this.onReply(reply, sent))
      }
      const timer = setTimeout(() => finish({status: "timeout"}), REPLY_TIMEOUT)
      try {
        this.pushEvent("autosave", payload).then(finish, () => finish({status: "offline"}))
      } catch (_) {
        finish({status: "offline"})
      }
    }).then(ok => {
      this.inFlight = null
      if (this.again && ok) {
        this.again = false
        return this.save()
      }
      this.again = false
      return ok
    }).then(ok => {
      const waiters = this.waiters
      this.waiters = []
      waiters.forEach(w => w(ok))
      return ok
    })

    return this.inFlight
  },

  onReply(reply, sent) {
    reply = reply || {}
    switch (reply.status) {
      case "saved":
        this.retries = 0
        this.savedJSON = sent
        this.savedText = reply.saved_at ? `Saved · ${reply.saved_at}` : "Saved"
        this.el.dataset.savedLabel = this.savedText
        this.showSavedTitle(reply.title)
        if (this.isDirty()) {
          this.setStatus("pending", "Saving…")
          this.saveTimer = setTimeout(() => this.save(), SAVE_DELAY)
        } else {
          this.setStatus("saved", this.savedText)
        }
        return true
      case "empty":
        this.savedJSON = sent
        this.showIdle()
        return true
      case "invalid":
        // The server names the reason (and the field) every time.
        this.setStatus("error", reply.message || "Not saved – check the highlighted fields")
        return false
      case "conflict":
        this.conflict = true
        this.setStatus("error", `Not saved – ${reply.by || "someone"} changed this note`)
        return false
      case "retry":
        // The app answered but could not write just now; it says why.
        this.retryLater("retry", reply.message || "Not saved yet – trying again…")
        return false
      case "stale":
        // This editor was replaced (the note was reopened): nothing to report.
        this.showIdle()
        return false
      case "gone":
        this.setStatus("error", "Not saved – this note was deleted or you can no longer edit it")
        return false
      case "timeout":
        if (this.isOnline()) {
          this.retryLater("retry", "OSNotepad is taking too long to reply – trying again…")
          return false
        }
        this.retryLater("offline", "Offline – will save when back")
        return false
      default:
        // No answer: the app is restarting or the connection dropped.
        this.retryLater("offline", "Offline – will save when back")
        return false
    }
  },

  isOnline() {
    try {
      return !this.offline && !!this.liveSocket && this.liveSocket.isConnected()
    } catch (_) {
      return false
    }
  },

  retryLater(state, text) {
    const n = this.retries || 0
    this.retries = n + 1
    this.setStatus(state, text)
    clearTimeout(this.retryTimer)
    this.retryTimer = setTimeout(() => this.save(), RETRY_DELAYS[Math.min(n, RETRY_DELAYS.length - 1)])
  },

  // The title the note is saved under, in grey while the field is empty.
  showSavedTitle(title) {
    if (!this.title || !title || this.title.placeholder === title) return
    this.title.placeholder = title
    this.sizeTitle()
  },

  // Nothing to send: green "Saved" once the note exists, or a neutral
  // "Not saved yet" for a new note that has never been saved.
  showIdle() {
    if (this.savedText || this.noteId) {
      this.setStatus("saved", this.savedText || this.el.dataset.savedLabel || "Saved")
    } else {
      this.setStatus("new", "Not saved yet")
    }
  },

  setStatus(state, text) {
    const el = document.getElementById("save-status")
    if (!el) return
    el.dataset.state = state
    const label = el.querySelector("[data-status-text]")
    if (label) label.textContent = text
    el.title = state === "saved" ? "Changes are saved automatically" : text
  },

  // Navigation was held: save, then go on (or ask if it can't be saved).
  // With `stay` only the list changes (its order or page): the note stays
  // open, at the address the save gave it.
  leave(detail, stay = false) {
    const go = () => {
      this.bypass = true
      const href = stay
        ? window.location.pathname + new URL(detail.href, window.location.href).search
        : detail.href
      if (detail.patch) this.js().patch(href)
      else this.js().navigate(href)
      setTimeout(() => { this.bypass = false }, 0)
    }

    if (this.conflict) return this.askLeave(go, this.unsavedReason())

    this.save().then(ok => {
      if (ok || stay || !this.isDirty()) go()
      else this.askLeave(go, this.unsavedReason())
    })
  },

  // The window is closing (close.js): save, then let it close, or ask when
  // the text can't be saved. `answer` takes "ask", "stay" or "close".
  closing(answer) {
    const close = () => answer("close")
    const ask = () => {
      answer("ask")
      this.askLeave(close, this.unsavedReason(), {verb: "Close", stay: () => answer("stay")})
    }
    // Text typed while a save was on its way is saved too.
    const saveAll = () => this.save().then(ok => ok && this.isDirty() && !this.isBlank() ? saveAll() : ok)
    const late = new Promise(resolve => setTimeout(() => resolve(false), CLOSE_TIMEOUT))

    this.closeLeaveDialog()
    Promise.race([saveAll(), late]).then(ok => ok ? close() : ask())
  },

  unsavedReason() {
    return this.conflict
      ? "Someone else changed this note, so your latest changes were not saved."
      : "Your latest changes could not be saved yet."
  },

  // Asks whether to go on without saving. `verb` is "Leave" (the page) or
  // "Close" (the window); `stay` is told when the user keeps editing.
  askLeave(go, reason, {verb = "Leave", stay = () => {}} = {}) {
    const dialog = document.getElementById("unsaved-dialog")
    if (!dialog) return go()
    const keep = dialog.querySelector("#unsaved-keep")
    const discard = dialog.querySelector("#unsaved-discard")
    dialog.querySelector("#unsaved-title").textContent = `${verb} without saving?`
    dialog.querySelector("[data-reason]").textContent = reason
    discard.textContent = `${verb} without saving`
    dialog.hidden = false
    keep.focus()
    this.closeLeaveDialog = () => {
      dialog.hidden = true
      keep.onclick = discard.onclick = dialog.onkeydown = null
      this.closeLeaveDialog = () => {}
    }
    keep.onclick = () => {
      this.closeLeaveDialog()
      this.focusContent()
      stay()
    }
    dialog.onkeydown = e => { if (e.key === "Escape") keep.onclick() }
    discard.onclick = () => {
      this.closeLeaveDialog()
      this.savedJSON = this.payloadJSON()
      go()
    }
  },

  closeLeaveDialog() {},

  snapshot() {
    return {html: this.content.innerHTML, sel: this.selectionPath()}
  },

  pushUndo(snap = this.snapshot()) {
    const top = this.undoStack[this.undoStack.length - 1]
    if (top && top.html === snap.html) return
    this.undoStack.push(snap)
    if (this.undoStack.length > UNDO_LIMIT) this.undoStack.shift()
    this.redoStack = []
  },

  // Typing is undone a word-ish burst at a time, not a letter at a time.
  recordTyping() {
    if (!this.burst) this.pushUndo()
    clearTimeout(this.burst)
    this.burst = setTimeout(() => { this.burst = null }, TYPING_BURST)
  },

  endBurst() {
    clearTimeout(this.burst)
    this.burst = null
  },

  undo() {
    this.endBurst()
    const snap = this.undoStack.pop()
    if (!snap) return
    this.redoStack.push(this.snapshot())
    this.restore(snap)
  },

  redo() {
    this.endBurst()
    const snap = this.redoStack.pop()
    if (!snap) return
    this.undoStack.push(this.snapshot())
    this.restore(snap)
  },

  restore(snap) {
    this.content.innerHTML = snap.html
    this.content.focus()
    this.restoreSelection(snap.sel)
    this.changed()
    this.syncToolbar()
  },

  selectionPath() {
    const range = this.currentRange()
    if (!range) return null
    let node = range.startContainer
    let offset = range.startOffset
    if (node.nodeType === 1 && offset > 0 && node.childNodes[offset - 1].nodeType === 3) {
      node = node.childNodes[offset - 1]
      offset = node.length
    } else if (node.nodeType === 1) {
      offset = this.nodesBefore(node, offset)
    }
    // Pieces of text side by side are one piece once the HTML is read back.
    while (node.nodeType === 3 && node.previousSibling && node.previousSibling.nodeType === 3) {
      node = node.previousSibling
      offset += node.length
    }
    const path = []
    while (node && node !== this.content) {
      path.unshift(this.nodesBefore(node.parentNode, [...node.parentNode.childNodes].indexOf(node)))
      node = node.parentNode
    }
    return node ? {path, offset} : null
  },

  // How many of the first `count` nodes in `parent` there are once the HTML is
  // read back: empty text is gone, and text side by side is one node.
  nodesBefore(parent, count) {
    return [...parent.childNodes].slice(0, count).filter(n => n.nodeType !== 3 || n.length > 0)
      .filter((n, i, all) => n.nodeType !== 3 || i === 0 || all[i - 1].nodeType !== 3).length
  },

  restoreSelection(sel) {
    let node = this.content
    let offset = null
    if (sel) {
      for (const i of sel.path) {
        if (!node.childNodes[i]) { node = null; break }
        node = node.childNodes[i]
      }
      if (node) offset = Math.min(sel.offset, node.nodeType === 3 ? node.length : node.childNodes.length)
    }
    const range = document.createRange()
    if (node && offset !== null) {
      range.setStart(node, offset)
    } else {
      range.selectNodeContents(this.content)
      range.collapse(false)
    }
    range.collapse(true)
    this.select(range)
  },

  currentRange() {
    const sel = window.getSelection()
    if (!sel || sel.rangeCount === 0) return null
    const range = sel.getRangeAt(0)
    return this.content.contains(range.commonAncestorContainer) ? range : null
  },

  select(range) {
    const sel = window.getSelection()
    sel.removeAllRanges()
    sel.addRange(range)
    this.lastRange = range.cloneRange()
  },

  focusContent(atStart = false) {
    this.content.focus()
    if (atStart) {
      const range = document.createRange()
      const first = this.content.querySelector(TEXT_BLOCKS) || this.content
      range.selectNodeContents(first)
      range.collapse(true)
      this.select(range)
    } else if (!this.currentRange() && this.lastRange && this.content.contains(this.lastRange.startContainer)) {
      this.select(this.lastRange)
    }
  },

  anchorElement() {
    const range = this.currentRange() || this.lastRange
    if (!range) return null
    const node = range.startContainer
    const el = node.nodeType === 1 ? node : node.parentElement
    return this.content.contains(el) ? el : null
  },

  closestIn(selector, from = this.anchorElement()) {
    if (!from) return null
    const el = from.closest(selector)
    return el && this.content.contains(el) && el !== this.content ? el : null
  },

  // The top-level element (a child of the text box) the caret is in.
  topBlock(from = this.anchorElement()) {
    let el = from
    if (!el) return null
    while (el.parentElement && el.parentElement !== this.content) el = el.parentElement
    return el.parentElement === this.content ? el : null
  },

  // The paragraph-like blocks the selection touches.
  selectedBlocks() {
    const range = this.currentRange() || this.lastRange
    if (!range) return []
    const all = [...this.content.querySelectorAll("p, h1, h2, h3, h4, h5, h6, div, blockquote > *, pre")]
      .filter(b => !b.closest("li, td, th") && range.intersectsNode(b))
    const start = this.closestIn("p, h1, h2, h3, h4, h5, h6, div, pre")
    return all.length ? all : (start ? [start] : [])
  },

  run(cmd, value) {
    if (cmd === "image") return this.pickImage()
    if (cmd === "undo") return this.undo()
    if (cmd === "redo") return this.redo()

    this.focusContent()
    this.endBurst()
    this.pushUndo()

    switch (cmd) {
      case "bold":
      case "italic":
      case "underline":
      case "strikeThrough":
        this.exec(cmd)
        break
      case "block":
        this.setBlock(value)
        break
      case "font":
        this.setFont(value)
        break
      case "color":
        this.setColor("foreColor", value, "color")
        break
      case "highlight":
        this.setColor("hiliteColor", value, "background-color")
        break
      case "align":
        this.exec({left: "justifyLeft", center: "justifyCenter", right: "justifyRight", justify: "justifyFull"}[value] || "justifyLeft")
        break
      case "ul":
      case "ol":
      case "task":
        this.setList(cmd)
        break
      case "indent":
        this.indent(1)
        break
      case "outdent":
        this.indent(-1)
        break
      case "code":
        this.toggleCode()
        break
      case "table":
        this.insertTable()
        break
      case "rowAbove":
      case "rowBelow":
      case "colLeft":
      case "colRight":
      case "deleteRow":
      case "deleteCol":
      case "deleteTable":
        this.tableOp(cmd)
        break
      case "hr":
        this.insertRule()
        break
      case "clear":
        this.clearFormat()
        break
    }

    this.tidyDom()
    this.ensureParagraph()
    this.changed()
    this.syncToolbar()
  },

  exec(cmd, value = null, css = false) {
    try {
      document.execCommand("styleWithCSS", false, css)
      document.execCommand(cmd, false, value)
    } finally {
      try { document.execCommand("styleWithCSS", false, false) } catch (_) {}
    }
  },

  setBlock(tag) {
    const quote = this.closestIn("blockquote")
    if (tag === "blockquote") {
      if (quote) {
        this.keepCaret(() => this.unwrap(quote))
      } else {
        this.exec("formatBlock", "<blockquote>")
        this.tidyQuotes()
      }
      return
    }
    const current = this.closestIn("p, h1, h2, h3, h4, h5, h6, pre, div")
    const same = current && current.tagName.toLowerCase() === tag
    this.exec("formatBlock", `<${same ? "p" : tag}>`)
  },

  // The browser puts a quote's text straight into the quote. Here its lines
  // are paragraphs, as in a saved note: only then can Enter leave the quote.
  tidyQuotes() {
    const loose = n => !(n.nodeType === 1 && n.matches(TOP_BLOCKS))
    const holds = n => n.nodeType === 3 ? n.data.trim() !== "" : n.nodeType === 1
    const quotes = [...this.content.querySelectorAll("blockquote")]
      .filter(q => !q.firstElementChild || [...q.childNodes].some(n => loose(n) && holds(n)))
    if (!quotes.length) return

    this.keepCaret(() => {
      for (const quote of quotes) {
        let line = null
        for (const node of [...quote.childNodes]) {
          if (!loose(node)) {
            line = null
          } else if (line || holds(node)) {
            if (!line) {
              line = document.createElement("p")
              node.before(line)
            }
            line.appendChild(node)
          }
        }
        if (!quote.firstElementChild) quote.innerHTML = "<p><br></p>"
      }
    })
  },

  // Runs `change`, which moves nodes around, and puts the selection back on
  // the same nodes: the browser loses it when a node moves.
  keepCaret(change) {
    const sel = window.getSelection()
    if (!this.currentRange()) return change()

    const mark = (node, offset) => {
      const child = node.nodeType === 1 && (node.childNodes[offset] || node.lastChild)
      return child ? {child, after: offset >= node.childNodes.length} : {node, offset}
    }
    const find = ({child, after, node, offset}) => {
      if (!child) return [node, offset]
      return [child.parentNode, [...child.parentNode.childNodes].indexOf(child) + (after ? 1 : 0)]
    }
    const ends = [mark(sel.anchorNode, sel.anchorOffset), mark(sel.focusNode, sel.focusOffset)]
    change()
    if (!ends.every(e => this.content.contains(e.child || e.node))) return
    sel.setBaseAndExtent(...find(ends[0]), ...find(ends[1]))
    this.lastRange = sel.getRangeAt(0).cloneRange()
  },

  // Takes a quote (or any wrapper) away, keeping what is inside as blocks.
  unwrap(el) {
    const parent = el.parentNode
    let run = null
    for (const child of [...el.childNodes]) {
      const block = child.nodeType === 1 && child.matches(TOP_BLOCKS)
      if (block) {
        run = null
        parent.insertBefore(child, el)
      } else {
        if (!run) {
          run = document.createElement("p")
          parent.insertBefore(run, el)
        }
        run.appendChild(child)
      }
    }
    el.remove()
  },

  setFont(choice) {
    if (choice === "sans") {
      this.exec("fontName", SENTINEL_FONT, true)
      this.stripStyle("font-family", v => v.includes(SENTINEL_FONT))
    } else if (FONTS[choice]) {
      this.exec("fontName", FONTS[choice], true)
    }
  },

  setColor(command, hex, prop) {
    if (hex && /^#[0-9a-f]{6}$/i.test(hex)) {
      this.exec(command, hex, true)
    } else {
      this.exec(command, SENTINEL, true)
      this.stripStyle(prop, v => v.replace(/\s/g, "") === SENTINEL_RGB.replace(/\s/g, "") || v.toLowerCase() === SENTINEL)
      if (prop === "background-color") {
        const range = this.currentRange()
        for (const mark of this.content.querySelectorAll("mark")) {
          if (range && range.intersectsNode(mark)) this.unwrapInline(mark)
        }
      }
    }
  },

  // Removes one CSS property wherever it has the marker value, and drops
  // spans and <font>s left with nothing to say.
  stripStyle(prop, matches) {
    for (const el of this.content.querySelectorAll("[style], font")) {
      if (el.tagName === "FONT") {
        const attr = prop === "color" ? "color" : prop === "font-family" ? "face" : null
        if (attr && el.hasAttribute(attr) && matches(el.getAttribute(attr))) el.removeAttribute(attr)
        if (!el.attributes.length) this.unwrapInline(el)
        continue
      }
      const value = el.style.getPropertyValue(prop)
      if (value && matches(value)) {
        el.style.removeProperty(prop)
        if (!el.getAttribute("style")) el.removeAttribute("style")
        if (el.tagName === "SPAN" && !el.attributes.length) this.unwrapInline(el)
      }
    }
  },

  unwrapInline(el) {
    const parent = el.parentNode
    if (!parent) return
    while (el.firstChild) parent.insertBefore(el.firstChild, el)
    el.remove()
  },

  setList(kind) {
    const list = this.closestIn("ul, ol")
    const isTask = list && list.dataset.type === "taskList"

    if (kind === "task") {
      if (list && isTask) {
        this.exec("insertUnorderedList")
      } else {
        if (!list || list.tagName === "OL") this.exec("insertUnorderedList")
        const ul = this.closestIn("ul")
        if (ul) this.makeTaskList(ul)
      }
    } else if (kind === "ul") {
      if (list && isTask) {
        this.plainList(list)
      } else {
        this.exec("insertUnorderedList")
      }
    } else {
      this.exec("insertOrderedList")
    }
    this.normalizeLists()
  },

  // The browser's list command can leave the new list inside the paragraph
  // it came from (<p><ul>…</ul></p>). Lift it out, keeping any text before
  // and after it as paragraphs of their own, and keep the caret where it was.
  liftLists() {
    const blank = (el) => ![...el.childNodes].some((n) =>
      n.nodeType === Node.TEXT_NODE ? n.data.trim() !== "" : n.nodeType === Node.ELEMENT_NODE && n.tagName !== "BR")

    for (const list of this.content.querySelectorAll("p > ul, p > ol")) {
      const p = list.parentElement
      const sel = window.getSelection()
      const r = sel.rangeCount ? sel.getRangeAt(0) : null
      const saved = r && list.contains(r.startContainer) && list.contains(r.endContainer)
        ? [r.startContainer, r.startOffset, r.endContainer, r.endOffset] : null

      const after = document.createElement("p")
      while (list.nextSibling) after.appendChild(list.nextSibling)
      p.after(list)
      if (!blank(after)) list.after(after)
      if (blank(p)) p.remove()

      if (saved) {
        const range = document.createRange()
        range.setStart(saved[0], saved[1])
        range.setEnd(saved[2], saved[3])
        sel.removeAllRanges()
        sel.addRange(range)
      }
    }
  },

  makeTaskList(ul) {
    ul.dataset.type = "taskList"
    for (const li of ul.children) {
      if (li.tagName === "LI" && !li.dataset.checked) li.dataset.checked = "false"
    }
  },

  plainList(ul) {
    delete ul.dataset.type
    for (const li of ul.children) delete li.dataset.checked
  },

  normalizeLists() {
    this.liftLists()
    for (const list of this.content.querySelectorAll("ul, ol")) {
      const task = list.tagName === "UL" && list.dataset.type === "taskList"
      if (!task) delete list.dataset.type
      for (const li of list.children) {
        if (li.tagName !== "LI") continue
        if (task && li.dataset.checked !== "true") li.dataset.checked = "false"
        if (!task) delete li.dataset.checked
      }
    }
  },

  // A new item in a checklist starts unticked.
  freshTaskItem() {
    const li = this.closestIn("li")
    if (li && li.parentElement.dataset.type === "taskList" && li.textContent.trim() === "") {
      li.dataset.checked = "false"
    }
  },

  indent(step) {
    if (this.closestIn("li")) {
      this.exec(step > 0 ? "indent" : "outdent")
      this.normalizeLists()
      return
    }
    for (const block of this.selectedBlocks()) {
      const now = Number(block.dataset.indent || 0)
      const next = Math.max(0, Math.min(MAX_INDENT, now + step))
      if (next) block.dataset.indent = String(next)
      else delete block.dataset.indent
    }
  },

  toggleCode() {
    const code = this.closestIn("code")
    if (code && !code.closest("pre")) {
      this.unwrapInline(code)
      return
    }
    const range = this.currentRange()
    if (!range || range.collapsed || this.closestIn("pre")) return
    this.exec("insertHTML", `<code>${escapeHTML(range.toString())}</code>`)
  },

  clearFormat() {
    this.exec("removeFormat")
    const range = this.currentRange()
    if (!range) return
    for (const el of this.content.querySelectorAll("mark, code, font, span")) {
      if (!el.closest("pre") && range.intersectsNode(el)) this.unwrapInline(el)
    }
  },

  // Puts a new block after the one the caret is in (or instead of it, when
  // that one is an empty line), with an empty line after it to type into.
  placeBlock(node) {
    const top = this.topBlock()
    const emptyLine = top && top.matches("p, div") && top.textContent.trim() === "" && !top.querySelector("img")
    if (!top) {
      this.content.appendChild(node)
    } else if (emptyLine) {
      top.replaceWith(node)
    } else {
      top.after(node)
    }
    let next = node.nextElementSibling
    if (!next || !next.matches("p, h1, h2, h3, div")) {
      next = document.createElement("p")
      next.innerHTML = "<br>"
      node.after(next)
    }
    return next
  },

  caretInto(el, atEnd = false) {
    const range = document.createRange()
    range.selectNodeContents(el)
    range.collapse(!atEnd)
    this.select(range)
  },

  insertTable() {
    if (this.closestIn("table")) return
    const table = document.createElement("table")
    const body = table.createTBody()
    for (let r = 0; r < 3; r++) {
      const row = body.insertRow()
      for (let c = 0; c < 3; c++) {
        const cell = document.createElement(r === 0 ? "th" : "td")
        cell.innerHTML = "<br>"
        row.appendChild(cell)
      }
    }
    this.placeBlock(table)
    this.caretInto(table.querySelector("th"))
  },

  tableOp(op) {
    const cell = this.closestIn("td, th")
    const table = cell && cell.closest("table")
    if (!table) return
    const row = cell.parentElement
    const rows = [...table.rows]
    const col = [...row.cells].indexOf(cell)
    const blank = tag => {
      const el = document.createElement(tag)
      el.innerHTML = "<br>"
      return el
    }

    if (op === "rowAbove" || op === "rowBelow") {
      const fresh = document.createElement("tr")
      const header = op === "rowAbove" && row.cells[0] && row.cells[0].tagName === "TH" && row === rows[0]
      for (let i = 0; i < row.cells.length; i++) fresh.appendChild(blank(header ? "th" : "td"))
      if (op === "rowAbove") row.before(fresh)
      else row.after(fresh)
      this.caretInto(fresh.cells[Math.min(col, fresh.cells.length - 1)])
    } else if (op === "colLeft" || op === "colRight") {
      for (const r of rows) {
        const ref = r.cells[Math.min(col, r.cells.length - 1)]
        const fresh = blank(ref && ref.tagName === "TH" ? "th" : "td")
        if (!ref) r.appendChild(fresh)
        else if (op === "colLeft") ref.before(fresh)
        else ref.after(fresh)
      }
      const target = row.cells[op === "colLeft" ? col : col + 1]
      if (target) this.caretInto(target)
    } else if (op === "deleteRow") {
      const next = row.nextElementSibling || row.previousElementSibling
      row.remove()
      if (!table.rows.length) return this.removeTable(table)
      this.caretInto(next.cells[Math.min(col, next.cells.length - 1)])
    } else if (op === "deleteCol") {
      for (const r of rows) if (r.cells[col]) r.cells[col].remove()
      if (!table.rows[0] || !table.rows[0].cells.length) return this.removeTable(table)
      this.caretInto(row.cells[Math.max(0, col - 1)])
    } else if (op === "deleteTable") {
      this.removeTable(table)
    }
  },

  removeTable(table) {
    let next = table.nextElementSibling
    if (!next) {
      next = document.createElement("p")
      next.innerHTML = "<br>"
      table.after(next)
    }
    table.remove()
    this.caretInto(next)
  },

  // Backspace and Delete next to or around a table. Returns true when handled.
  tableKey(e) {
    const back = e.key === "Backspace"

    // Second press on a picked table removes it.
    if (this.picked) {
      e.preventDefault()
      const table = this.picked
      this.unpickTable()
      this.dropTable(table)
      return true
    }

    const range = this.currentRange()
    if (!range) return false

    // A selection that covers whole tables: remove them with the rest.
    if (!range.collapsed) {
      const whole = [...this.content.querySelectorAll("table")].filter(t => this.covers(range, t))
      if (!whole.length) return false
      e.preventDefault()
      this.endBurst()
      this.pushUndo()
      range.deleteContents()
      for (const t of whole) if (t.isConnected) t.remove()
      this.content.querySelectorAll("table").forEach(t => { if (!t.querySelector("td, th")) t.remove() })
      range.collapse(true)
      this.select(range)
      this.ensureParagraph()
      this.ensureLineBreak()
      this.changed()
      this.syncToolbar()
      this.placeTableBar()
      return true
    }

    // Backspace at the start of an empty table's first cell removes it.
    const cell = this.closestIn("td, th")
    if (cell) {
      const table = cell.closest("table")
      const first = table.querySelector("th, td")
      if (back && cell === first && this.caretAtStart(cell) && table.textContent.trim() === "" &&
          !table.querySelector("img")) {
        e.preventDefault()
        this.dropTable(table)
        return true
      }
      return false
    }

    // Next to a table: the first press picks it, the second removes it.
    const block = this.topBlock()
    if (!block) return false
    const table = back ? block.previousElementSibling : block.nextElementSibling
    if (!table || table.tagName !== "TABLE") return false
    if (back ? !this.caretAtStart(block) : !this.caretAtEnd(block)) return false
    e.preventDefault()
    this.pickTable(table, block)
    return true
  },

  covers(range, node) {
    const r = document.createRange()
    r.selectNode(node)
    return range.compareBoundaryPoints(Range.START_TO_START, r) <= 0 &&
      range.compareBoundaryPoints(Range.END_TO_END, r) >= 0
  },

  pickTable(table, from) {
    this.unpickTable()
    table.classList.add("rt-table-picked")
    this.picked = table
    this.pickedFrom = from
    this.setStatus("warn", "Press again to delete the table")
  },

  unpickTable() {
    const table = this.picked
    this.picked = null
    this.pickedFrom = null
    if (!table) return
    table.classList.remove("rt-table-picked")
    if (!table.getAttribute("class")) table.removeAttribute("class")
    if (!this.isDirty() && !this.inFlight) this.showIdle()
    else if (!this.inFlight) this.changed()
  },

  // The pick lasts while the caret stays in the line it was made from.
  pickedAt(range) {
    return this.pickedFrom && this.pickedFrom.isConnected && this.pickedFrom.contains(range.startContainer)
  },

  dropTable(table) {
    this.focusContent()
    this.endBurst()
    this.pushUndo()
    this.removeTable(table)
    this.ensureParagraph()
    this.changed()
    this.syncToolbar()
    this.placeTableBar()
  },

  // A small bar on the table the caret is in: add or remove rows and
  // columns, or delete the table. It lives on <body>, outside LiveView.
  buildTableBar() {
    const bar = document.createElement("div")
    bar.className = "rt-tablebar"
    bar.setAttribute("role", "toolbar")
    bar.setAttribute("aria-label", "Table")
    bar.hidden = true
    const items = [
      ["rowBelow", "hero-plus-mini", "Row", "Add a row below"],
      ["colRight", "hero-plus-mini", "Column", "Add a column to the right"],
      ["deleteRow", "hero-minus-mini", "Row", "Delete this row"],
      ["deleteCol", "hero-minus-mini", "Column", "Delete this column"],
      ["deleteTable", "hero-trash-mini", "Delete table", "Delete the whole table"],
    ]
    for (const [cmd, icon, label, title] of items) {
      if (cmd === "deleteRow" || cmd === "deleteTable") {
        const sep = document.createElement("span")
        sep.className = "rt-tablebar-sep"
        bar.appendChild(sep)
      }
      const b = document.createElement("button")
      b.type = "button"
      b.className = cmd === "deleteTable" ? "rt-tablebar-btn rt-tablebar-danger" : "rt-tablebar-btn"
      b.dataset.tableCmd = cmd
      b.id = `rt-tablebar-${cmd}`
      b.title = title
      b.setAttribute("aria-label", title)
      const i = document.createElement("span")
      i.className = `${icon} size-4`
      i.setAttribute("aria-hidden", "true")
      b.append(i, document.createTextNode(label))
      bar.appendChild(b)
    }
    bar.addEventListener("mousedown", e => e.preventDefault())
    bar.addEventListener("click", e => {
      const b = e.target.closest("[data-table-cmd]")
      if (!b) return
      this.run(b.dataset.tableCmd)
      this.placeTableBar()
    })
    document.body.appendChild(bar)
    this.tableBar = bar
  },

  placeTableBar() {
    const bar = this.tableBar
    if (!bar) return
    const range = this.currentRange()
    const cell = range && this.closestIn("td, th")
    const table = cell && cell.closest("table")
    // A toolbar menu open over the text would sit under the bar.
    if (!table || this.menu || !document.contains(this.content)) {
      bar.hidden = true
      return
    }
    bar.hidden = false
    const box = table.getBoundingClientRect()
    const own = bar.getBoundingClientRect()
    const scroller = this.content.closest(".editor-scroll") || document.documentElement
    const view = scroller.getBoundingClientRect()
    let top = box.top - own.height - 6
    if (top < view.top + 4) top = box.bottom + 6
    if (box.bottom < view.top || box.top > view.bottom) {
      bar.hidden = true
      return
    }
    const left = Math.max(8, Math.min(box.right - own.width, window.innerWidth - own.width - 8))
    bar.style.top = `${top}px`
    bar.style.left = `${left}px`
  },

  insertRule() {
    const hr = document.createElement("hr")
    this.caretInto(this.placeBlock(hr))
  },

  pickImage() {
    if (!this.noteId) {
      this.setStatus("warn", "Write something first – then you can add images")
      return
    }
    const range = this.currentRange()
    if (range) this.lastRange = range.cloneRange()
    const input = document.querySelector("#image-upload-form input[type=file]")
    if (input) input.click()
  },

  uploadImages(files) {
    if (!this.noteId) {
      this.setStatus("warn", "Write something first – then you can add images")
      return
    }
    const images = [...files].filter(f => /^image\/(png|jpeg|gif|webp)$/.test(f.type)).slice(0, 1)
    if (!images.length) return
    this.setStatus("saving", "Adding image…")
    this.upload("image", images)
  },

  insertImage(src, alt) {
    this.content.focus()
    if (this.lastRange && this.content.contains(this.lastRange.startContainer)) this.select(this.lastRange)
    this.endBurst()
    this.pushUndo()
    const img = document.createElement("img")
    img.setAttribute("src", src)
    img.setAttribute("alt", alt || "")
    this.caretInto(this.placeBlock(img))
    this.changed()
    this.save()
  },

  updateImageButton() {
    // The Image button and its copy in the More menu.
    for (const button of this.toolbar.querySelectorAll("[data-cmd='image']")) {
      button.disabled = !this.noteId
      button.title = this.noteId ? "Add an image (PNG, JPEG, GIF or WebP, up to 5 MB)" : "Write something first – then you can add images"
    }
  },

  reveal(el) {
    if (!el) return
    el.scrollIntoView({block: "center", behavior: "auto"})
    el.classList.add("rt-flash")
    setTimeout(() => el.classList.remove("rt-flash"), 1200)
  },

  onKeydown(e) {
    const mod = e.ctrlKey || e.metaKey
    const key = e.key.toLowerCase()

    if ((e.key === "Backspace" || e.key === "Delete") && !mod && !e.altKey) {
      if (this.tableKey(e)) return
    } else if (this.picked && !["Shift", "Control", "Alt", "Meta"].includes(e.key)) {
      this.unpickTable()
    }

    if (this.slashState && this.slashKey(e)) return

    if (mod && !e.altKey) {
      if (key === "z" && !e.shiftKey) { e.preventDefault(); return this.undo() }
      if ((key === "z" && e.shiftKey) || key === "y") { e.preventDefault(); return this.redo() }
      const marks = {b: "bold", i: "italic", u: "underline"}
      if (marks[key] && !e.shiftKey) { e.preventDefault(); return this.run(marks[key]) }
      if (key === "x" && e.shiftKey) { e.preventDefault(); return this.run("strikeThrough") }
      if (key === "e" && !e.shiftKey) { e.preventDefault(); return this.run("code") }
      if (e.altKey === false && e.shiftKey && ["7", "8", "9"].includes(e.key)) {
        e.preventDefault()
        return this.run({7: "ol", 8: "ul", 9: "task"}[e.key])
      }
      if (key === "enter") {
        const li = this.closestIn("li")
        if (li && li.parentElement.dataset.type === "taskList") {
          e.preventDefault()
          this.toggleTask(li)
        }
        return
      }
    }
    if (mod && e.altKey && ["0", "1", "2", "3"].includes(e.key)) {
      e.preventDefault()
      return this.run("block", e.key === "0" ? "p" : `h${e.key}`)
    }

    if (e.key === "Tab") {
      const cell = this.closestIn("td, th")
      if (cell) {
        e.preventDefault()
        return this.moveCell(cell, e.shiftKey ? -1 : 1)
      }
      if (this.closestIn("pre")) {
        e.preventDefault()
        if (!e.shiftKey) {
          this.recordTyping()
          this.exec("insertText", "  ")
        }
        return
      }
      if (this.closestIn("li") || this.selectedBlocks().length) {
        e.preventDefault()
        return this.run(e.shiftKey ? "outdent" : "indent")
      }
    }

    if (e.key === "ArrowDown" && !mod) {
      // Down from a quote or code block that ends the note: a line to go to.
      const top = this.topBlock()
      if (top && top.matches("blockquote, pre")) this.ensureParagraph()
    }

    if (e.key === "Enter" && !e.shiftKey && !mod) {
      const pre = this.closestIn("pre")
      if (pre) {
        e.preventDefault()
        return this.enterInCode(pre)
      }
      if (this.closestIn("blockquote")) this.tidyQuotes()
      const block = this.closestIn("p, h1, h2, h3, div")
      const quote = block && block.parentElement && block.parentElement.tagName === "BLOCKQUOTE" ? block.parentElement : null
      if (quote && block.textContent.trim() === "" && block === quote.lastElementChild) {
        // An empty last line in a quote: leave the quote.
        e.preventDefault()
        this.endBurst()
        this.pushUndo()
        block.remove()
        this.leaveBlock(quote)
        return
      }
      const heading = this.closestIn("h1, h2, h3")
      if (heading && this.caretAtEnd(heading)) {
        // After a heading comes normal text.
        e.preventDefault()
        this.pushUndo()
        const p = document.createElement("p")
        p.innerHTML = "<br>"
        heading.after(p)
        this.caretInto(p)
        this.changed()
        return
      }
    }

    if (e.key === "Backspace" && !mod) {
      const block = this.closestIn("h1, h2, h3, pre")
      if (block && block.textContent === "" && this.caretAtStart(block)) {
        // Backspace in an empty heading or code block makes it normal text.
        e.preventDefault()
        this.run("block", "p")
        return
      }
      const quote = this.closestIn("blockquote")
      if (quote && this.blankBlock(quote)) {
        // And so does Backspace in an empty quote.
        e.preventDefault()
        this.run("block", "blockquote")
      }
    }
  },

  caretAtEnd(el) {
    const range = this.currentRange()
    if (!range || !range.collapsed) return false
    const end = document.createRange()
    end.selectNodeContents(el)
    end.setStart(range.endContainer, range.endOffset)
    return end.toString() === ""
  },

  caretAtStart(el) {
    const range = this.currentRange()
    if (!range || !range.collapsed) return false
    const before = document.createRange()
    before.selectNodeContents(el)
    before.setEnd(range.startContainer, range.startOffset)
    return before.toString() === ""
  },

  // Enter in a code block is a new line. On an empty last line it leaves the
  // block, so Enter twice at the end leaves it.
  enterInCode(pre) {
    const range = this.currentRange()
    const [before, after] = this.codeAround(pre, range)
    // The browser keeps one line break after the caret, only so that an empty
    // last line has a height.
    const atEnd = range.collapsed && (after === "" || after === "\n")
    if (atEnd && (before === "" || before.endsWith("\n"))) {
      this.endBurst()
      this.pushUndo()
      pre.textContent = before.slice(0, -1)
      this.leaveBlock(pre)
      return
    }
    this.recordTyping()
    this.exec("insertLineBreak")
  },

  // The code before and after the selection, with every line break as "\n":
  // some browsers write "\n" in a code block, others <br>.
  codeAround(pre, range) {
    const text = part => {
      const box = part.cloneContents()
      box.querySelectorAll("br").forEach(br => br.replaceWith("\n"))
      return box.textContent
    }
    const before = document.createRange()
    before.selectNodeContents(pre)
    const after = before.cloneRange()
    if (pre.contains(range.startContainer)) before.setEnd(range.startContainer, range.startOffset)
    if (pre.contains(range.endContainer)) after.setStart(range.endContainer, range.endOffset)
    return [text(before), text(after)]
  },

  // True for a block with nothing in it but one empty line.
  blankBlock(el) {
    return el.textContent.trim() === "" && el.children.length <= 1 &&
      !el.querySelector("img, table, hr, ul, ol, pre")
  },

  // Puts the caret on the line below a quote or code block: the empty line
  // that is there already, or a new one. A block left empty goes away.
  leaveBlock(el) {
    let next = el.nextElementSibling
    if (!next || !next.matches("p") || !this.blankBlock(next)) {
      next = document.createElement("p")
      next.innerHTML = "<br>"
      el.after(next)
    }
    if (el.textContent.trim() === "" && !el.querySelector("img, table, hr, ul, ol, pre")) el.remove()
    this.caretInto(next)
    next.scrollIntoView({block: "nearest"})
    this.changed()
  },

  moveCell(cell, step) {
    const cells = [...cell.closest("table").querySelectorAll("th, td")]
    const i = cells.indexOf(cell) + step
    if (i >= 0 && i < cells.length) {
      this.caretInto(cells[i], true)
    } else if (step > 0) {
      this.endBurst()
      this.pushUndo()
      this.tableOp("rowBelow")
      this.changed()
    }
  },

  onContentClick(e) {
    const li = e.target.closest("li")
    if (li && li.parentElement && li.parentElement.dataset.type === "taskList" && this.content.contains(li)) {
      const box = li.getBoundingClientRect()
      if (e.clientX < box.left + 26 && e.clientY < box.top + 28) {
        e.preventDefault()
        this.toggleTask(li)
      }
    }
  },

  toggleTask(li) {
    this.endBurst()
    this.pushUndo()
    li.dataset.checked = li.dataset.checked === "true" ? "false" : "true"
    this.changed()
  },

  onPaste(e) {
    const data = e.clipboardData
    if (!data) return
    e.preventDefault()
    this.insertData(data)
  },

  onDrop(e) {
    const data = e.dataTransfer
    if (!data || this.dragging) return
    e.preventDefault()
    const range = document.caretRangeFromPoint
      ? document.caretRangeFromPoint(e.clientX, e.clientY)
      : null
    if (range && this.content.contains(range.startContainer)) this.select(range)
    else this.focusContent()
    this.insertData(data)
  },

  insertData(data) {
    const files = [...(data.files || [])].filter(f => f.type.startsWith("image/"))
    if (files.length) return this.uploadImages(files)

    this.endBurst()
    this.pushUndo()
    const text = data.getData("text/plain") || ""
    const html = data.getData("text/html") || ""

    if (this.closestIn("pre")) {
      this.exec("insertText", text)
    } else if (html.trim()) {
      const doc = new DOMParser().parseFromString(html, "text/html")
      const blocks = serialize(doc.body, {paste: true}).content
      const out = renderBlocks(blocks)
      if (out) this.exec("insertHTML", out)
    } else if (text.includes("\n")) {
      const out = text.replace(/\r\n?/g, "\n").split(/\n/)
        .map(line => `<p>${line ? escapeHTML(line) : "<br>"}</p>`).join("")
      this.exec("insertHTML", out)
    } else if (text) {
      this.exec("insertText", text)
    }
    this.tidyDom()
    this.normalizeLists()
    this.changed()
  },

  checkSlash() {
    const range = this.currentRange()
    const block = this.closestIn(TEXT_BLOCKS)
    if (!range || !range.collapsed || !block || block.closest("pre")) return this.closeSlash()
    const before = document.createRange()
    before.selectNodeContents(block)
    before.setEnd(range.startContainer, range.startOffset)
    const m = before.toString().match(/(?:^|\s)\/([\p{L}\d ]{0,24})$/u)
    if (!m || m[1].startsWith(" ")) return this.closeSlash()
    const query = m[1].toLowerCase().trim()
    const items = SLASH_ITEMS.filter(item =>
      (item.cmd !== "table" || !this.closestIn("table")) &&
      (!query || item.label.toLowerCase().includes(query) || item.keys.includes(query))
    )
    if (!items.length) return this.closeSlash()
    const active = this.slashState && this.slashState.query === query ? this.slashState.active : 0
    this.slashState = {query, typed: m[1].length + 1, items, active: Math.min(active, items.length - 1)}
    this.drawSlash(range)
  },

  drawSlash(range) {
    const {items, active} = this.slashState
    this.slash.innerHTML = items.map((item, i) => `
      <button type="button" role="option" class="rt-slash-item" data-index="${i}"
        aria-selected="${i === active}" tabindex="-1">
        <span class="rt-slash-icon" aria-hidden="true">${escapeHTML(item.icon)}</span>
        <span class="rt-slash-text">
          <span class="rt-slash-label">${escapeHTML(item.label)}</span>
          <span class="rt-slash-hint">${escapeHTML(item.hint)}</span>
        </span>
      </button>`).join("")
    this.slash.hidden = false

    const rects = range.getClientRects()
    const rect = rects.length ? rects[rects.length - 1] : this.closestIn(TEXT_BLOCKS).getBoundingClientRect()
    const box = this.slash.getBoundingClientRect()
    const below = rect.bottom + 6 + box.height < window.innerHeight
    const top = below ? rect.bottom + 6 : Math.max(8, rect.top - box.height - 6)
    const left = Math.min(rect.left, window.innerWidth - box.width - 8)
    this.slash.style.top = `${top}px`
    this.slash.style.left = `${Math.max(8, left)}px`

    if (!this.slashBound) {
      this.slashBound = true
      this.slash.addEventListener("mousedown", e => e.preventDefault())
      this.slash.addEventListener("click", e => {
        const item = e.target.closest("[data-index]")
        if (item) this.chooseSlash(Number(item.dataset.index))
      })
    }
    const current = this.slash.querySelector("[aria-selected='true']")
    if (current) current.scrollIntoView({block: "nearest"})
  },

  slashKey(e) {
    const state = this.slashState
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault()
      const n = state.items.length
      state.active = (state.active + (e.key === "ArrowDown" ? 1 : -1) + n) % n
      const range = this.currentRange()
      if (range) this.drawSlash(range)
      return true
    }
    if (e.key === "Enter" || e.key === "Tab") {
      e.preventDefault()
      this.chooseSlash(state.active)
      return true
    }
    if (e.key === "Escape") {
      e.preventDefault()
      this.closeSlash()
      return true
    }
    return false
  },

  chooseSlash(index) {
    const state = this.slashState
    const item = state && state.items[index]
    this.closeSlash()
    if (!item) return
    // Take away the "/query" that was typed.
    const range = this.currentRange()
    if (range && range.startContainer.nodeType === 3 && range.startOffset >= state.typed) {
      const del = document.createRange()
      del.setStart(range.startContainer, range.startOffset - state.typed)
      del.setEnd(range.startContainer, range.startOffset)
      this.select(del)
      this.exec("delete")
    } else {
      for (let i = 0; i < state.typed; i++) this.exec("delete")
    }
    this.ensureLineBreak()
    this.run(item.cmd, item.value)
  },

  closeSlash() {
    if (!this.slashState) return
    this.slashState = null
    if (this.slash) {
      this.slash.hidden = true
      this.slash.innerHTML = ""
    }
  },

  toggleMenu(button) {
    const menu = button.parentElement.querySelector("[data-rt-menu]")
    const open = this.menu === menu
    this.closeMenus()
    if (open || !menu) return
    const range = this.currentRange()
    if (range) this.lastRange = range.cloneRange()
    menu.hidden = false
    button.setAttribute("aria-expanded", "true")
    this.menu = menu
    this.placeTableBar()
    // Keep the menu inside the window.
    menu.style.left = ""
    menu.style.right = ""
    const box = menu.getBoundingClientRect()
    if (box.right > window.innerWidth - 8) {
      menu.style.left = "auto"
      menu.style.right = "0"
    }
    const first = menu.querySelector("button:not([disabled])")
    if (first && document.activeElement === button) first.focus()
  },

  closeMenus() {
    if (!this.toolbar) return
    for (const menu of this.toolbar.querySelectorAll("[data-rt-menu]")) menu.hidden = true
    for (const b of this.toolbar.querySelectorAll("[data-menu]")) b.setAttribute("aria-expanded", "false")
    const was = this.menu
    this.menu = null
    if (was) this.placeTableBar()
  },

  syncToolbar() {
    if (!this.toolbar) return
    const el = this.anchorElement()
    const state = cmd => {
      try { return document.queryCommandState(cmd) } catch (_) { return false }
    }
    const inside = !!el
    const press = (selector, on) => {
      for (const b of this.toolbar.querySelectorAll(selector)) b.setAttribute("aria-pressed", on ? "true" : "false")
    }

    press("[data-cmd='bold']", inside && state("bold"))
    press("[data-cmd='italic']", inside && state("italic"))
    press("[data-cmd='underline']", inside && state("underline"))
    press("[data-cmd='strikeThrough']", inside && state("strikeThrough"))
    press("[data-cmd='code']", inside && !!this.closestIn("code", el) && !this.closestIn("pre", el))

    const list = inside && this.closestIn("ul, ol", el)
    const task = list && list.dataset.type === "taskList"
    press("[data-cmd='ul']", list && list.tagName === "UL" && !task)
    press("[data-cmd='ol']", list && list.tagName === "OL")
    press("[data-cmd='task']", task)

    const quote = inside && this.closestIn("blockquote", el)
    const block = inside && this.closestIn("p, h1, h2, h3, pre", el)
    const tag = quote ? "blockquote" : block ? block.tagName.toLowerCase() : "p"
    press("[data-cmd='block']", false)
    press(`[data-cmd='block'][data-value='${tag}']`, true)
    const blockLabel = this.toolbar.querySelector("[data-block-label]")
    if (blockLabel) blockLabel.textContent = BLOCK_LABELS[tag] || "Normal text"

    const font = inside ? fontChoice(getComputedStyle(el).fontFamily) || "sans" : "sans"
    press("[data-cmd='font']", false)
    press(`[data-cmd='font'][data-value='${font}']`, true)
    const fontLabel = this.toolbar.querySelector("[data-font-label]")
    if (fontLabel) fontLabel.textContent = FONT_LABELS[font]

    const alignEl = inside && this.closestIn("p, h1, h2, h3, li, td, th, div, pre", el)
    let align = alignEl ? getComputedStyle(alignEl).textAlign : "left"
    if (align === "start") align = "left"
    if (align === "end") align = "right"
    press("[data-cmd='align']", false)
    press(`[data-cmd='align'][data-value='${align}']`, true)
    const alignButton = this.toolbar.querySelector("[data-menu='align']")
    if (alignButton) alignButton.dataset.align = align

    const cell = inside && this.closestIn("td, th", el)
    for (const b of this.toolbar.querySelectorAll("[data-table-op]")) b.disabled = !cell
    for (const b of this.toolbar.querySelectorAll("[data-cmd='table']")) b.disabled = !!cell

    const colorBar = this.toolbar.querySelector("[data-color-bar]")
    if (colorBar) {
      const color = inside ? getComputedStyle(el).color : ""
      colorBar.style.backgroundColor = color
    }

    // The bar's buttons and their copies in the More menu.
    for (const b of this.toolbar.querySelectorAll("[data-cmd='undo']")) b.disabled = this.undoStack.length === 0
    for (const b of this.toolbar.querySelectorAll("[data-cmd='redo']")) b.disabled = this.redoStack.length === 0
  },

  // The text box always holds at least one paragraph to type in.
  ensureParagraph() {
    const c = this.content
    if (!c.firstElementChild && c.textContent.trim() === "") {
      c.innerHTML = "<p><br></p>"
    }
    // Text typed straight into the box goes into a paragraph.
    for (const node of [...c.childNodes]) {
      if (node.nodeType === 3 && node.textContent.trim() !== "") {
        const p = document.createElement("p")
        node.before(p)
        p.appendChild(node)
      }
    }
    // Anything at the very end that is not a line of text gets a line after it.
    const last = c.lastElementChild
    if (last && last.matches("table, hr, img, blockquote, pre")) {
      const p = document.createElement("p")
      p.innerHTML = "<br>"
      c.appendChild(p)
    }
  },

  ensureLineBreak() {
    const block = this.closestIn(TEXT_BLOCKS)
    if (block && block.textContent === "" && !block.querySelector("br, img")) {
      block.innerHTML = "<br>"
      this.caretInto(block)
    }
  },

  // The browser adds style spans when it joins lines of different kinds
  // ("font-size: 16px; ..."). They are not the user's formatting: unwrap them.
  tidyDom() {
    for (const el of this.content.querySelectorAll("[style]")) {
      const style = el.getAttribute("style")
      if (/font-size|line-height|letter-spacing|font-variant|white-space|word-spacing/.test(style)) {
        if (el.tagName === "SPAN" || el.tagName === "FONT") this.unwrapInline(el)
        else el.style.cssText = el.style.textAlign ? `text-align: ${el.style.textAlign}` : ""
      }
      if (el.getAttribute("style") === "") el.removeAttribute("style")
    }
    for (const el of this.content.querySelectorAll("[class]")) {
      if (!el.classList.contains("rt-hint") && !el.classList.contains("rt-flash") &&
          !el.classList.contains("rt-table-picked")) el.removeAttribute("class")
    }
  },

  markEmpty() {
    const c = this.content
    const empty = c.textContent.trim() === "" &&
      !c.querySelector("img, table, hr, ul, ol, pre, blockquote, h1, h2, h3") &&
      c.querySelectorAll("p, div").length <= 1
    if (empty) c.dataset.empty = "true"
    else delete c.dataset.empty
  },

  // "Press / for commands" on the empty line the caret is in.
  // The browser copies the class when Enter splits the line or the line
  // becomes a list item, so every stale copy is cleared, not just the first:
  // a copy left in a checklist item would draw over its box.
  markHint() {
    const block = this.closestIn("p")
    // Only a plain empty paragraph gets the hint: never one that holds a
    // list, table or picture, so it can never draw over a checkbox.
    const plain = block && [...block.children].every((c) => c.tagName === "BR")
    const want = plain && block.parentElement === this.content && block.textContent === "" &&
      !this.content.dataset.empty ? block : null
    for (const el of this.content.querySelectorAll(".rt-hint")) {
      if (el === want) continue
      el.classList.remove("rt-hint")
      if (!el.getAttribute("class")) el.removeAttribute("class")
    }
    if (want && !want.classList.contains("rt-hint")) want.classList.add("rt-hint")
  },

  // A title is one line of text: pasted line breaks become spaces.
  oneLineTitle() {
    const {value, selectionStart} = this.title
    if (!/[\r\n]/.test(value)) return
    const flat = text => text.replace(/\s*[\r\n]+\s*/g, " ")
    this.title.value = flat(value)
    const caret = Math.min(flat(value.slice(0, selectionStart)).length, this.title.value.length)
    this.title.setSelectionRange(caret, caret)
  },

  sizeTitle() {
    this.title.style.height = "auto"
    this.title.style.height = `${this.title.scrollHeight}px`
  },

  countTitle() {
    if (!this.counter || !this.title) return
    const n = [...this.title.value].length
    this.counter.textContent = `${n} / 200`
    this.counter.dataset.near = n >= 180 ? "true" : "false"
  },
}
