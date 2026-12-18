// What the note editor can write. The server checks the same list
// (Notepad.Notes.Content) and draws notes with the same HTML
// (NotepadWeb.NotesLive.Doc), so a note looks the same before and after a
// reload.

// The three font choices, as CSS font lists. Must match Doc.fonts/0.
export const FONTS = {
  sans: "'Noto Sans', ui-sans-serif, system-ui, sans-serif",
  serif: "Georgia, Cambria, serif",
  mono: "ui-monospace, monospace",
}

export const FONT_LABELS = {sans: "Noto Sans", serif: "Serif", mono: "Mono"}

// Text colours and highlight colours offered in the toolbar. Any #rrggbb is
// accepted, these are just the swatches.
export const TEXT_COLORS = [
  ["Default", null],
  ["Grey", "#6b7280"],
  ["Red", "#dc2626"],
  ["Orange", "#ea580c"],
  ["Amber", "#ca8a04"],
  ["Green", "#16a34a"],
  ["Teal", "#0d9488"],
  ["Blue", "#2563eb"],
  ["Purple", "#7c3aed"],
  ["Pink", "#db2777"],
]

export const HIGHLIGHTS = [
  ["None", null],
  ["Yellow", "#fef08a"],
  ["Green", "#bbf7d0"],
  ["Blue", "#bfdbfe"],
  ["Purple", "#e9d5ff"],
  ["Pink", "#fbcfe8"],
  ["Orange", "#fed7aa"],
  ["Grey", "#e5e7eb"],
]

export const DEFAULT_HIGHLIGHT = "#fef08a"

// Marks are always written in this order, so the same text gives the same JSON.
export const MARK_ORDER = ["bold", "italic", "underline", "strike", "code", "textStyle", "highlight"]

// Image addresses the server accepts: this app's own note images.
export const IMAGE_SRC = /^\/notes\/\d+\/assets\/\d+$/

export function escapeHTML(text) {
  return String(text)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;")
}

// "#abc", "#aabbcc", "rgb(1, 2, 3)" or "rgba(1, 2, 3, 0.5)" as "#rrggbb".
// Transparent, "inherit" and anything else give null.
export function toHex(value) {
  if (!value) return null
  const v = String(value).trim().toLowerCase()
  let m = v.match(/^#([0-9a-f]{6})$/)
  if (m) return "#" + m[1]
  m = v.match(/^#([0-9a-f])([0-9a-f])([0-9a-f])$/)
  if (m) return "#" + m[1] + m[1] + m[2] + m[2] + m[3] + m[3]
  m = v.match(/^rgba?\(\s*(\d+)[\s,]+(\d+)[\s,]+(\d+)(?:[\s,/]+([\d.]+%?))?\s*\)$/)
  if (m) {
    if (m[4] !== undefined && parseFloat(m[4]) === 0) return null
    return "#" + [m[1], m[2], m[3]].map(n => Math.min(255, +n).toString(16).padStart(2, "0")).join("")
  }
  return null
}

// A CSS font list back to one of the three choices.
export function fontChoice(family) {
  if (!family) return null
  const f = family.toLowerCase()
  if (f.includes("mono") || f.includes("courier") || f.includes("consolas")) return "mono"
  if (f.includes("sans") || f.includes("inter") || f.includes("arial") || f.includes("helvetica")) return "sans"
  if (f.includes("serif") || f.includes("georgia") || f.includes("times") || f.includes("cambria")) return "serif"
  return null
}
