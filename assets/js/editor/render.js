// Draws a document as HTML, the same way the server does
// (NotepadWeb.NotesLive.Doc). Used for pasted content, after serialize() has
// reduced it to the document format, so only known tags are ever written and
// every text and attribute is escaped.

import {FONTS, IMAGE_SRC, escapeHTML} from "./schema"

const HEX = /^#[0-9a-fA-F]{6}$/

export function renderBlocks(blocks) {
  return (blocks || []).map(block).join("")
}

function block(n) {
  switch (n.type) {
    case "paragraph":
      return `<p${blockAttrs(n)}>${inline(n)}</p>`
    case "heading": {
      const level = [1, 2, 3].includes(n.attrs && n.attrs.level) ? n.attrs.level : 1
      return `<h${level}${blockAttrs(n)}>${inline(n)}</h${level}>`
    }
    case "blockquote":
      return `<blockquote>${children(n).length ? renderBlocks(n.content) : "<p><br></p>"}</blockquote>`
    case "codeBlock":
      return `<pre>${children(n).map(c => c.type === "text" ? escapeHTML(c.text) : c.type === "hardBreak" ? "\n" : "").join("")}</pre>`
    case "bulletList":
      return `<ul>${items(n)}</ul>`
    case "orderedList": {
      const start = n.attrs && n.attrs.start > 1 ? ` start="${+n.attrs.start}"` : ""
      return `<ol${start}>${items(n)}</ol>`
    }
    case "taskList":
      return `<ul data-type="taskList">${items(n)}</ul>`
    case "table":
      return `<table><tbody>${children(n).map(row =>
        `<tr>${children(row).map(cell => {
          const tag = cell.type === "tableHeader" ? "th" : "td"
          return `<${tag}>${flow(cell)}</${tag}>`
        }).join("")}</tr>`).join("")}</tbody></table>`
    case "image": {
      const src = n.attrs && n.attrs.src
      if (!src || !IMAGE_SRC.test(src)) return ""
      return `<img src="${escapeHTML(src)}" alt="${escapeHTML((n.attrs && n.attrs.alt) || "")}">`
    }
    case "horizontalRule":
      return "<hr>"
    default:
      return ""
  }
}

function flow(n) {
  const list = children(n)
  if (!list.length) return "<br>"
  if (list.length === 1 && list[0].type === "paragraph" && !list[0].attrs) return inline(list[0])
  return renderBlocks(list)
}

function items(n) {
  return children(n).map(item => {
    const checked = item.type === "taskItem" ? ` data-checked="${!!(item.attrs && item.attrs.checked)}"` : ""
    return `<li${checked}>${flow(item)}</li>`
  }).join("")
}

function blockAttrs(n) {
  const a = n.attrs || {}
  let out = ""
  if (["center", "right", "justify"].includes(a.textAlign)) out += ` style="text-align:${a.textAlign}"`
  if (Number.isInteger(a.indent) && a.indent >= 1 && a.indent <= 6) out += ` data-indent="${a.indent}"`
  return out
}

function inline(n) {
  const list = children(n)
  if (!list.length) return "<br>"
  const html = list.map(inlineNode).join("")
  return list[list.length - 1].type === "hardBreak" ? html + "<br>" : html
}

function inlineNode(n) {
  if (n.type === "hardBreak") return "<br>"
  if (n.type !== "text") return ""
  return (n.marks || []).reduce((html, mark) => wrap(mark, html), escapeHTML(n.text))
}

function wrap(mark, html) {
  const a = mark.attrs || {}
  switch (mark.type) {
    case "bold": return `<strong>${html}</strong>`
    case "italic": return `<em>${html}</em>`
    case "underline": return `<u>${html}</u>`
    case "strike": return `<s>${html}</s>`
    case "code": return `<code>${html}</code>`
    case "highlight":
      return HEX.test(a.color) ? `<mark style="background-color:${a.color}">${html}</mark>` : html
    case "textStyle": {
      const style = []
      if (HEX.test(a.color)) style.push(`color:${a.color}`)
      if (FONTS[a.fontFamily]) style.push(`font-family:${FONTS[a.fontFamily]}`)
      return style.length ? `<span style="${style.join(";")}">${html}</span>` : html
    }
    default:
      return html
  }
}

function children(n) {
  return Array.isArray(n.content) ? n.content : []
}
