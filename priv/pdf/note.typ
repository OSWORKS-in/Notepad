// OSNotepad: one note as a PDF (export, FR-18).
//
// OSNotepad writes the note to note.json, with its pictures beside it, and runs
// osnotepad-pdf on this file. Everything below reads that JSON as data:
// the note's text is never read as Typst markup, so nothing in a note can
// change this page or run code.
//
// note.json:
//   title     the note's title ("Untitled note" when it has none)
//   meta      the grey line under the title: owner, dates, amount
//   footer    the title, shortened, for the page footer
//   content   the note's blocks, as OSNotepad stores them (Notepad.Notes.Content);
//             a picture's "src" is a file beside note.json, with "width" in points
//   restore   the name of a file beside note.json to attach to the PDF: the note
//             as OSNotepad stores it, so the PDF can be imported back into OSNotepad

#let note = json("note.json")

#let ink = rgb("#1f2328")
#let muted = rgb("#57606a")
#let rule-color = rgb("#d0d7de")
#let soft = rgb("#f3f5f8")
#let head-fill = rgb("#eef2f8")
#let brand = rgb("#2f54c8")

// The note's fonts are bundled with OSNotepad, and so are Noto Sans Tamil and
// Noto Sans Devanagari, so Tamil and Hindi print on any computer. Other Indian
// scripts use the computer's own fonts: Noto and Lohit on Linux, Nirmala UI on
// Windows, the Sangam and Kohinoor fonts on macOS.
#let scripts = (
  "Noto Sans Tamil", "Lohit Tamil", "Nirmala UI", "Tamil Sangam MN",
  "Noto Sans Devanagari", "Lohit Devanagari", "Kohinoor Devanagari", "Devanagari Sangam MN",
  "Noto Sans Telugu", "Lohit Telugu", "Noto Sans Kannada", "Lohit Kannada",
  "Noto Sans Malayalam", "Lohit Malayalam", "Noto Sans Bengali", "Lohit Bengali",
  "Noto Sans Gujarati", "Lohit Gujarati", "Noto Sans Gurmukhi", "Lohit Gurmukhi",
  "Noto Sans Oriya", "Lohit Odia", "Noto Sans Symbols", "Noto Sans Symbols 2",
  "DejaVu Sans", "Segoe UI Symbol", "Noto Color Emoji", "Segoe UI Emoji", "Apple Color Emoji",
)
#let families = (
  sans: ("Noto Sans",) + scripts,
  serif: ("Noto Serif", "Noto Serif Tamil", "Noto Serif Devanagari") + scripts,
  mono: ("Noto Sans Mono", "DejaVu Sans Mono") + scripts,
  lato: ("Lato", "Noto Sans") + scripts,
  quicksand: ("Quicksand", "Noto Sans") + scripts,
  carlito: ("Carlito", "Noto Sans") + scripts,
  caladea: ("Caladea", "Noto Serif") + scripts,
  times: ("Liberation Serif", "Noto Serif") + scripts,
)

#set document(title: note.title)
#if note.at("restore", default: none) != none {
  pdf.attach(
    note.restore,
    relationship: "source",
    mime-type: "application/json",
    description: "This note, for importing into OSNotepad",
  )
}
#set page(
  paper: "a4",
  margin: (x: 2cm, top: 2cm, bottom: 2.3cm),
  footer: context {
    set text(size: 8pt, fill: muted)
    [OSNotepad · #note.footer]
    h(1fr)
    [Page #counter(page).display() of #counter(page).final().first()]
  },
)
#set text(font: families.sans, size: 10.5pt, fill: ink, lang: "en", fallback: true)
#set par(leading: 0.62em, spacing: 0.85em)
#set list(indent: 0.4em, body-indent: 0.6em, spacing: 0.55em)
#set enum(indent: 0.4em, body-indent: 0.6em, spacing: 0.55em)
#show heading: set block(above: 1.15em, below: 0.6em)
#show heading.where(level: 1): set text(size: 16pt, weight: "bold")
#show heading.where(level: 2): set text(size: 13.5pt, weight: "bold")
#show heading.where(level: 3): set text(size: 11.5pt, weight: "bold")
#show raw: set text(font: families.mono, size: 9pt)

// One piece of text with its formatting.
#let marked(body, marks) = {
  let out = body
  for m in marks {
    let kind = m.at("type", default: "")
    let attrs = m.at("attrs", default: (:))
    if kind == "bold" {
      out = text(weight: "bold", out)
    } else if kind == "italic" {
      out = emph(out)
    } else if kind == "underline" {
      out = underline(out)
    } else if kind == "strike" {
      out = strike(out)
    } else if kind == "code" {
      out = highlight(fill: soft, extent: 1pt, text(font: families.mono, size: 0.9em, out))
    } else if kind == "textStyle" {
      if "color" in attrs { out = text(fill: rgb(attrs.color), out) }
      if "fontFamily" in attrs {
        out = text(font: families.at(attrs.fontFamily, default: families.sans), out)
      }
    } else if kind == "highlight" and "color" in attrs {
      out = highlight(fill: rgb(attrs.color), extent: 1pt, out)
    }
  }
  out
}

#let inline(nodes) = {
  for n in nodes {
    let kind = n.at("type", default: "")
    if kind == "text" {
      marked(n.at("text", default: ""), n.at("marks", default: ()))
    } else if kind == "hardBreak" {
      linebreak()
    }
  }
}

#let aligned(attrs, body) = {
  let a = attrs.at("textAlign", default: "left")
  let indent = attrs.at("indent", default: 0) * 1.5em
  let placed = if a == "center" { align(center, body) } else if a == "right" {
    align(right, body)
  } else { body }
  if indent > 0em { pad(left: indent, placed) } else { placed }
}

#let checkbox(checked) = box(
  width: 0.78em,
  height: 0.78em,
  baseline: 0.1em,
  radius: 2pt,
  stroke: if checked { 0.8pt + brand } else { 0.8pt + muted },
  fill: if checked { brand } else { none },
  if checked {
    place(center + horizon, text(fill: white, size: 0.62em, weight: "bold", sym.checkmark))
  },
)

// A block, or a list of blocks, as OSNotepad stores them.
#let render(node) = {
  if type(node) == array {
    for n in node { render(n) }
    return
  }

  let kind = node.at("type", default: "")
  let attrs = node.at("attrs", default: (:))
  let kids = node.at("content", default: ())

  if kind == "doc" {
    render(kids)
    return
  }

  if kind == "paragraph" {
    if kids.len() == 0 {
      block(height: 0.55em)
    } else {
      aligned(attrs, par(justify: attrs.at("textAlign", default: "") == "justify", inline(kids)))
    }
  } else if kind == "heading" {
    aligned(attrs, heading(level: attrs.at("level", default: 1), outlined: false, inline(kids)))
  } else if kind == "blockquote" {
    block(
      inset: (left: 11pt, y: 3pt),
      stroke: (left: 2.5pt + rule-color),
      text(fill: muted, render(kids)),
    )
  } else if kind == "codeBlock" {
    let code = kids.map(k => if k.at("type", default: "") == "hardBreak" { "\n" } else {
      k.at("text", default: "")
    })
    block(
      width: 100%,
      fill: soft,
      inset: 9pt,
      radius: 4pt,
      raw(if code.len() == 0 { "" } else { code.join() }, block: true),
    )
  } else if kind == "bulletList" {
    list(..kids.map(item => render(item.at("content", default: ()))))
  } else if kind == "orderedList" {
    enum(
      start: attrs.at("start", default: 1),
      ..kids.map(item => render(item.at("content", default: ()))),
    )
  } else if kind == "taskList" {
    block(
      grid(
        columns: (auto, 1fr),
        column-gutter: 0.6em,
        row-gutter: 0.55em,
        ..kids
          .map(item => {
            let checked = item.at("attrs", default: (:)).at("checked", default: false)
            let body = render(item.at("content", default: ()))
            (checkbox(checked), if checked { text(fill: muted, body) } else { body })
          })
          .flatten(),
      ),
    )
  } else if kind == "table" {
    let rows = kids.map(r => r.at("content", default: ()))
    let columns = calc.max(1, ..rows.map(r => r.len()))
    let cells = ()
    for row in rows {
      for c in row {
        let header = c.at("type", default: "") == "tableHeader"
        let body = render(c.at("content", default: ()))
        cells.push(table.cell(
          fill: if header { head-fill } else { none },
          if header { text(weight: "bold", body) } else { body },
        ))
      }
      for _ in range(columns - row.len()) { cells.push([]) }
    }
    block(
      width: 100%,
      table(
        columns: (1fr,) * columns,
        stroke: 0.6pt + rule-color,
        inset: (x: 7pt, y: 6pt),
        ..cells,
      ),
    )
  } else if kind == "image" and "src" in attrs {
    block(image(attrs.src, width: attrs.at("width", default: 300) * 1pt, alt: attrs.at("alt", default: none)))
  } else if kind == "horizontalRule" {
    block(above: 0.9em, below: 0.9em, line(length: 100%, stroke: 0.6pt + rule-color))
  }
}

#text(size: 20pt, weight: "bold", note.title)
#v(-4pt)
#text(size: 9pt, fill: muted, note.meta)
#v(-2pt)
#line(length: 100%, stroke: 0.8pt + rule-color)
#v(4pt)

#render(note.content)
