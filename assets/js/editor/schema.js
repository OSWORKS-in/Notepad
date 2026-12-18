// What the note editor can write. The server checks the same list
// (Notepad.Notes.Content) and draws notes with the same HTML
// (NotepadWeb.NotesLive.Doc), so a note looks the same before and after a
// reload.

// The font choices, as CSS font lists. Must match Doc.font_options/0.
export const FONTS = {
  sans: "'Noto Sans', ui-sans-serif, system-ui, sans-serif",
  serif: "'Noto Serif', Georgia, serif",
  mono: "'Noto Sans Mono', ui-monospace, monospace",
  lato: "Lato, 'Noto Sans', sans-serif",
  quicksand: "Quicksand, 'Noto Sans', sans-serif",
  carlito: "Carlito, Calibri, 'Noto Sans', sans-serif",
  caladea: "Caladea, Cambria, 'Noto Serif', serif",
  times: "'Liberation Serif', 'Times New Roman', Times, serif",
}

export const FONT_LABELS = {
  sans: "Noto Sans",
  serif: "Noto Serif",
  mono: "Noto Sans Mono",
  lato: "Lato",
  quicksand: "Quicksand",
  carlito: "Carlito",
  caladea: "Caladea",
  times: "Liberation Serif",
}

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

// The first font of a pasted or computed font list, matched in this order.
// Calibri, Cambria and Times have look-alikes bundled (Carlito, Caladea,
// Liberation Serif), so text pasted from an office file keeps its shape.
const FONT_MATCH = [
  [/mono|courier|consolas|menlo|monaco/, "mono"],
  [/^lato\b/, "lato"],
  [/^quicksand\b/, "quicksand"],
  [/^(carlito|calibri)\b/, "carlito"],
  [/^(caladea|cambria)\b/, "caladea"],
  [/^(liberation serif|times)\b/, "times"],
  [/sans|inter|arial|helvetica|segoe|system-ui/, "sans"],
  [/serif|georgia/, "serif"],
]

// A CSS font list back to one of the font choices.
export function fontChoice(family) {
  if (!family) return null
  const first = family.split(",")[0].trim().replace(/^["']|["']$/g, "").toLowerCase()
  for (const [test, key] of FONT_MATCH) if (test.test(first)) return key
  const f = family.toLowerCase()
  if (f.includes("monospace")) return "mono"
  if (f.includes("sans-serif")) return "sans"
  if (f.includes("serif")) return "serif"
  return null
}
