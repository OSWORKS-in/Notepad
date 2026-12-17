// Reads the editor's DOM (or pasted HTML) back into the note's JSON document.
//
// The browser's own editing commands leave many shapes of HTML behind
// (<b> or <span style="font-weight: bold">, <div> or <p>, lists nested
// straight inside lists...). This walks whatever is there and keeps only what
// the document format has; everything else is reduced to its text.
//
// With {paste: true} it is stricter, for HTML copied from elsewhere: colours,
// fonts, highlights and pictures are dropped, and whitespace is collapsed the
// way the page that it came from showed it.

import {DEFAULT_HIGHLIGHT, IMAGE_SRC, MARK_ORDER, fontChoice, toHex} from "./schema"

const BLOCK = new Set([
  "P", "DIV", "H1", "H2", "H3", "H4", "H5", "H6", "BLOCKQUOTE", "PRE", "UL", "OL", "LI",
  "TABLE", "THEAD", "TBODY", "TFOOT", "TR", "TH", "TD", "HR", "FIGURE", "SECTION",
  "ARTICLE", "HEADER", "FOOTER", "ASIDE", "NAV", "MAIN", "DL", "DT", "DD", "ADDRESS",
  "FIGCAPTION", "CAPTION", "CENTER", "DETAILS", "SUMMARY", "FORM", "FIELDSET",
])

const SKIP = new Set([
  "SCRIPT", "STYLE", "TEMPLATE", "NOSCRIPT", "IFRAME", "OBJECT", "EMBED", "SVG", "CANVAS",
  "VIDEO", "AUDIO", "INPUT", "BUTTON", "SELECT", "TEXTAREA", "HEAD", "TITLE", "META", "LINK",
])

const BLOCK_SELECTOR = [...BLOCK].join(",")

export function serialize(root, opts = {}) {
  const content = blocks(root.childNodes, opts)
  return {type: "doc", content: content.length ? content : [{type: "paragraph"}]}
}

function isBlock(node) {
  return node.nodeType === 1 && BLOCK.has(node.tagName)
}

// An inline element wrapping blocks (Google Docs wraps a whole paste in <b>):
// its blocks are read as if the wrapper were not there.
function wrapsBlocks(node) {
  return node.nodeType === 1 && !BLOCK.has(node.tagName) && node.querySelector(BLOCK_SELECTOR)
}

function blocks(nodes, opts) {
  const out = []
  let run = []
  const flush = () => {
    if (run.length) out.push(...paragraphs(run, {}, opts, false))
    run = []
  }

  for (const node of nodes) {
    if (node.nodeType === 1 && SKIP.has(node.tagName)) continue
    if (node.nodeType === 3 || (node.nodeType === 1 && !isBlock(node) && !wrapsBlocks(node))) {
      run.push(node)
    } else if (node.nodeType === 1) {
      flush()
      out.push(...(isBlock(node) ? block(node, opts) : blocks(node.childNodes, opts)))
    }
  }
  flush()
  return out
}

function block(el, opts) {
  const tag = el.tagName

  switch (tag) {
    case "H1": case "H2": case "H3": case "H4": case "H5": case "H6": {
      if (el.querySelector(BLOCK_SELECTOR)) return blocks(el.childNodes, opts)
      const level = Math.min(3, +tag[1])
      return paragraphs(el.childNodes, {level, ...blockAttrs(el, opts)}, opts, true, "heading")
    }

    case "BLOCKQUOTE": {
      const content = blocks(el.childNodes, opts)
      return [{type: "blockquote", content: content.length ? content : [{type: "paragraph"}]}]
    }

    case "PRE":
      return [codeBlock(el)]

    case "UL": {
      const task = el.dataset.type === "taskList" ||
        [...el.children].some(li => li.dataset && li.dataset.checked !== undefined) ||
        !!el.querySelector(":scope > li > input[type=checkbox]")
      const items = listItems(el, task ? "taskItem" : "listItem", opts)
      return items.length ? [{type: task ? "taskList" : "bulletList", content: items}] : []
    }

    case "OL": {
      const items = listItems(el, "listItem", opts)
      if (!items.length) return []
      const start = parseInt(el.getAttribute("start") || "1", 10)
      const list = {type: "orderedList", content: items}
      if (start > 1 && start < 100000) list.attrs = {start}
      return [list]
    }

    case "LI":
      return itemContent(el, opts)

    case "TABLE":
      return table(el, opts)

    case "HR":
      return [{type: "horizontalRule"}]

    case "P": case "DIV": case "ADDRESS": case "DT": case "DD": case "FIGCAPTION":
    case "CAPTION": case "CENTER": case "SUMMARY":
      if (el.querySelector(BLOCK_SELECTOR)) return blocks(el.childNodes, opts)
      return paragraphs(el.childNodes, blockAttrs(el, opts), opts, true)

    default:
      return blocks(el.childNodes, opts)
  }
}

function blockAttrs(el, opts) {
  const attrs = {}
  const align = (el.style && el.style.textAlign) || el.getAttribute("align") || (el.tagName === "CENTER" && "center")
  if (["center", "right", "justify"].includes(align)) attrs.textAlign = align
  if (!opts.paste) {
    const indent = parseInt(el.dataset && el.dataset.indent, 10)
    if (indent >= 1 && indent <= 6) attrs.indent = indent
  }
  return attrs
}

// Inline content as paragraphs (or a heading). A picture inside the text
// splits it: pictures are blocks of their own.
function paragraphs(nodes, attrs, opts, keepEmpty, type = "paragraph") {
  const items = []
  for (const node of nodes) inline(node, [], items, opts)

  const out = []
  let current = []
  const push = (force) => {
    const content = tidy(current)
    current = []
    if (!content.length && !force) return
    const node = {type}
    if (Object.keys(attrs).length) node.attrs = {...attrs}
    if (content.length) node.content = content
    out.push(node)
  }

  for (const item of items) {
    if (item.type === "image") {
      push(false)
      out.push(item)
    } else {
      current.push(item)
    }
  }

  const visible = current.some(i => i.type === "hardBreak" || /\S/.test(i.text))
  if (visible) {
    push(true)
  } else if (keepEmpty && out.length === 0) {
    // An empty line the user left on purpose.
    current = []
    push(true)
  }
  return out
}

function inline(node, marks, items, opts) {
  if (node.nodeType === 3) {
    let text = node.data.replace(/​/g, "").replace(/ /g, " ")
    if (opts.paste) text = text.replace(/[\t\n\r ]+/g, " ")
    const lines = text.split("\n")
    lines.forEach((line, i) => {
      if (i > 0) items.push({type: "hardBreak"})
      if (line) items.push(textNode(line, marks))
    })
    return
  }
  if (node.nodeType !== 1 || SKIP.has(node.tagName)) return

  if (node.tagName === "BR") {
    items.push({type: "hardBreak"})
    return
  }

  if (node.tagName === "IMG") {
    const src = node.getAttribute("src") || ""
    if (!opts.paste && IMAGE_SRC.test(src)) {
      const image = {type: "image", attrs: {src}}
      const alt = (node.getAttribute("alt") || "").slice(0, 255)
      if (alt) image.attrs.alt = alt
      items.push(image)
    }
    return
  }

  const next = marksOf(node, marks, opts)
  for (const child of node.childNodes) inline(child, next, items, opts)
}

function textNode(text, marks) {
  const node = {type: "text", text}
  if (marks.length) node.marks = marks
  return node
}

function marksOf(el, marks, opts) {
  const m = new Map(marks.map(x => [x.type, x]))
  const style = el.style || {}

  switch (el.tagName) {
    case "B": case "STRONG": m.set("bold", {type: "bold"}); break
    case "I": case "EM": case "CITE": case "DFN": case "VAR": m.set("italic", {type: "italic"}); break
    case "U": case "INS": m.set("underline", {type: "underline"}); break
    case "S": case "STRIKE": case "DEL": m.set("strike", {type: "strike"}); break
    case "CODE": case "KBD": case "SAMP": case "TT": m.set("code", {type: "code"}); break
    case "MARK":
      if (!opts.paste) m.set("highlight", {type: "highlight", attrs: {color: toHex(style.backgroundColor) || DEFAULT_HIGHLIGHT}})
      break
    case "FONT":
      if (!opts.paste) {
        setTextStyle(m, "color", toHex(el.getAttribute("color")))
        setTextStyle(m, "fontFamily", fontChoice(el.getAttribute("face")))
      }
      break
  }

  const weight = style.fontWeight
  if (weight === "bold" || weight === "bolder" || parseInt(weight, 10) >= 600) m.set("bold", {type: "bold"})
  else if (weight === "normal" || weight === "lighter" || (parseInt(weight, 10) > 0 && parseInt(weight, 10) < 600)) m.delete("bold")

  if (style.fontStyle === "italic" || style.fontStyle === "oblique") m.set("italic", {type: "italic"})
  else if (style.fontStyle === "normal") m.delete("italic")

  const decoration = `${style.textDecorationLine || ""} ${style.textDecoration || ""}`
  if (decoration.includes("underline")) m.set("underline", {type: "underline"})
  if (decoration.includes("line-through")) m.set("strike", {type: "strike"})

  if (!opts.paste) {
    if (style.color) {
      const hex = toHex(style.color)
      if (hex) setTextStyle(m, "color", hex)
      else unsetTextStyle(m, "color")
    }
    if (style.fontFamily) {
      const font = fontChoice(style.fontFamily)
      if (font) setTextStyle(m, "fontFamily", font)
    }
    if (style.backgroundColor) {
      const hex = toHex(style.backgroundColor)
      if (hex) m.set("highlight", {type: "highlight", attrs: {color: hex}})
      else m.delete("highlight")
    }
  }

  return MARK_ORDER.filter(t => m.has(t)).map(t => m.get(t))
}

function setTextStyle(m, key, value) {
  if (!value) return
  const attrs = {...((m.get("textStyle") || {}).attrs || {}), [key]: value}
  m.set("textStyle", {type: "textStyle", attrs})
}

function unsetTextStyle(m, key) {
  const current = m.get("textStyle")
  if (!current) return
  const attrs = {...current.attrs}
  delete attrs[key]
  if (Object.keys(attrs).length) m.set("textStyle", {type: "textStyle", attrs})
  else m.delete("textStyle")
}

// Joins neighbouring text with the same formatting and drops the line break
// the browser keeps at the end of a block to give it height.
function tidy(items) {
  const out = []
  for (const item of items) {
    const last = out[out.length - 1]
    if (item.type === "text" && last && last.type === "text" &&
        JSON.stringify(last.marks || []) === JSON.stringify(item.marks || [])) {
      out[out.length - 1] = {...last, text: last.text + item.text}
    } else {
      out.push(item)
    }
  }
  if (out.length && out[out.length - 1].type === "hardBreak") out.pop()
  return out
}

function codeBlock(el) {
  let text = ""
  const walk = (node) => {
    if (node.nodeType === 3) text += node.data.replace(/​/g, "").replace(/ /g, " ")
    else if (node.nodeType === 1 && node.tagName === "BR") text += "\n"
    else if (node.nodeType === 1 && !SKIP.has(node.tagName)) {
      if (isBlock(node) && text && !text.endsWith("\n")) text += "\n"
      node.childNodes.forEach(walk)
    }
  }
  el.childNodes.forEach(walk)
  text = text.replace(/\n$/, "")

  const content = []
  text.split("\n").forEach((line, i) => {
    if (i > 0) content.push({type: "hardBreak"})
    if (line) content.push({type: "text", text: line})
  })
  return content.length ? {type: "codeBlock", content} : {type: "codeBlock"}
}

function listItems(list, type, opts) {
  const items = []
  const newItem = (content, li) => {
    const item = {type, content: content.length ? content : [{type: "paragraph"}]}
    if (type === "taskItem") {
      const box = li && li.querySelector(":scope > input[type=checkbox]")
      item.attrs = {checked: !!li && (li.dataset.checked === "true" || (!!box && box.checked))}
    }
    return item
  }

  for (const child of list.childNodes) {
    if (child.nodeType === 1 && child.tagName === "LI") {
      items.push(newItem(itemContent(child, opts), child))
    } else if (child.nodeType === 1 && (child.tagName === "UL" || child.tagName === "OL")) {
      // The browser's indent puts a list straight inside a list: it belongs
      // to the item above it.
      const nested = block(child, opts)
      if (items.length) items[items.length - 1].content.push(...nested)
      else items.push(newItem([{type: "paragraph"}, ...nested], null))
    } else if (child.nodeType === 1 || (child.nodeType === 3 && /\S/.test(child.data))) {
      const content = child.nodeType === 1 && isBlock(child)
        ? block(child, opts)
        : paragraphs([child], {}, opts, false)
      if (content.length) items.push(newItem(content, null))
    }
  }
  return items
}

function itemContent(li, opts) {
  const content = blocks(li.childNodes, opts)
  return content.length ? content : [{type: "paragraph"}]
}

function table(el, opts) {
  const rows = [...el.querySelectorAll(":scope > tr, :scope > thead > tr, :scope > tbody > tr, :scope > tfoot > tr")]
  const parsed = rows
    .map(tr => [...tr.children].filter(c => c.tagName === "TD" || c.tagName === "TH").map(cell => {
      const content = blocks(cell.childNodes, opts)
      return {
        type: cell.tagName === "TH" ? "tableHeader" : "tableCell",
        content: content.length ? content : [{type: "paragraph"}],
      }
    }))
    .filter(cells => cells.length)

  if (!parsed.length) return []
  const width = Math.max(...parsed.map(r => r.length))
  const content = parsed.map(cells => {
    while (cells.length < width) cells.push({type: "tableCell", content: [{type: "paragraph"}]})
    return {type: "tableRow", content: cells}
  })
  return [{type: "table", content}]
}

// The plain text of a document, for the word count shown while typing.
export function plainText(doc) {
  const parts = []
  const walk = (node) => {
    if (node.type === "text") parts.push(node.text)
    else if (node.type === "hardBreak") parts.push("\n")
    if (node.content) {
      node.content.forEach(walk)
      if (node.type !== "text" && node.type !== "doc") parts.push("\n")
    }
  }
  walk(doc)
  return parts.join("")
}
