// Uses OSNotepad's real window like a person: makes the first Admin, writes a note,
// saves a backup with a password in a folder, and restores it.
//
//   node scripts/test-window.mjs <debugging port> <empty folder for the backup>
//
// For scripts/test-windows-install.ps1, with a new OSNotepad that has no users yet
// and whose window was started with --remote-debugging-port. Needs Node 22 or
// later, and no packages.

import {randomBytes} from "node:crypto"
import {readdirSync} from "node:fs"
import {join} from "node:path"

const [port, folder] = process.argv.slice(2)
if (!port || !folder) {
  console.error("Usage: node scripts/test-window.mjs <debugging port> <empty folder>")
  process.exit(2)
}

const username = "asha"
const password = `Test-${randomBytes(12).toString("hex")}`
const backupPassword = `Backup-${randomBytes(12).toString("hex")}`

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))
const q = JSON.stringify

function fail(text) {
  console.error(`    not true: ${text}`)
  process.exit(1)
}

function check(passed, text) {
  if (!passed) fail(text)
  console.log(`    ok: ${text}`)
}

// Tries again until the answer is not empty.
async function until(what, seconds, ask) {
  const end = Date.now() + seconds * 1000
  let problem
  while (Date.now() < end) {
    try {
      const answer = await ask()
      if (answer) return answer
    } catch (error) {
      problem = error
    }
    await sleep(100)
  }
  // The messages first: they say why, and can be far down in the page's text.
  const where = await run(`(() => {
    const messages = document.querySelector("#flash-group")?.innerText.trim() || "none"
    return location.pathname + "\\n    messages: " + messages + "\\n    page: " + document.body.innerText.slice(0, 1000)
  })()`).catch(() => "")
  fail(`${what} (waited ${seconds} seconds)${problem ? `\n    ${problem.message}` : ""}\n    ${where}`)
}

// --- The window -----------------------------------------------------------------

let socket
let last = 0
const waiting = new Map()

function send(method, params = {}) {
  return new Promise((resolve, reject) => {
    if (!socket) return reject(new Error("no window"))
    const id = ++last
    waiting.set(id, {resolve, reject})
    socket.send(JSON.stringify({id, method, params}))
  })
}

async function connect(url) {
  const ws = new WebSocket(url)
  await new Promise((resolve, reject) => {
    ws.onopen = resolve
    ws.onerror = () => reject(new Error("cannot connect to the window"))
  })
  ws.onmessage = message => {
    const {id, result, error} = JSON.parse(message.data)
    const answer = waiting.get(id)
    waiting.delete(id)
    if (error) answer?.reject(new Error(error.message))
    else answer?.resolve(result)
  }
  ws.onclose = () => fail("the window is still open")
  socket = ws
}

async function run(expression) {
  const {result, exceptionDetails} = await send("Runtime.evaluate", {expression, returnByValue: true})
  if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text)
  return result.value
}

const shown = (selector, seconds = 30) =>
  until(`${selector} is shown`, seconds, () => run(`!!document.querySelector(${q(selector)})`))

const at = (path, seconds = 60) =>
  until(`the page is ${path}`, seconds, () =>
    run(`location.pathname === ${q(path)} && document.readyState === "complete"`))

const connected = () => shown("[data-phx-main].phx-connected")

async function open(path) {
  await send("Page.navigate", {url: new URL(path, await run("location.origin")).href})
  await at(path)
  await connected()
}

const click = selector => run(`document.querySelector(${q(selector)}).click()`)

const type = (selector, text) =>
  run(`(() => {
    const field = document.querySelector(${q(selector)})
    field.focus()
    field.value = ${q(text)}
    field.dispatchEvent(new Event("input", {bubbles: true}))
  })()`)

async function newNote(title) {
  await open("/notes/new")
  await shown("#note_title")
  await type("#note_title", title)
  await until(`the note "${title}" is saved`, 30, () =>
    run(`document.querySelector("#save-status").dataset.state === "saved" && /^\\/notes\\/\\d+$/.test(location.pathname)`))
}

const inList = title => run(`document.querySelector("#notes").innerText.includes(${q(title)})`)

// --- The test -------------------------------------------------------------------

const target = await until("the window is open", 120, async () => {
  const pages = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()
  return pages.find(page => page.type === "page" && /^http:\/\/127\.0\.0\.1:\d+\/setup/.test(page.url))
})
await connect(target.webSocketDebuggerUrl)
await at("/setup")
check(true, "the window shows the first start")

await type("#setup-form [name='user[username]']", username)
await type("#setup-form [name='user[password]']", password)
await type("#setup-form [name='user[password_confirmation]']", password)
await click("#setup-submit")
await at("/account")
check(true, "the first Admin is made")

await newNote("Before the backup")

await open("/admin/backup")
await type("[name='backup[folder]']", folder)
await type("[name='backup[password]']", backupPassword)
await type("[name='backup[password_repeat]']", backupPassword)
await click("#backup-now")
await shown("#backup-done", 60)
const files = readdirSync(folder)
check(files.length === 1 && files[0].endsWith(".npbak"), `the backup is in the person's folder: ${files}`)

await newNote("After the backup")

await open("/admin/backup")
await type("[name='restore[file]']", join(folder, files[0]))
await click("#check-file")
await shown("[name='restore[password]']")
await type("[name='restore[password]']", backupPassword)
await click("#check-file")
await shown("#restore-confirm", 60)
await type("[name='confirm[word]']", "RESTORE")
await shown("#restore-now:not([disabled])")
await click("#restore-now")
await at("/login", 120)
check(true, "the backup is restored, and everyone is signed out")

await type("#login-form [name='session[username]']", username)
await type("#login-form [name='session[password]']", password)
await click("#login-submit")
await at("/")
await connected()
check(await inList("Before the backup"), "the note from before the backup is there")
check(!(await inList("After the backup")), "the note from after it is not")

process.exit(0)
