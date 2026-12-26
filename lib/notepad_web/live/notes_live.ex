defmodule NotepadWeb.NotesLive do
  @moduledoc """
  The notes screen: the list of notes (FR-09) beside the open note (FR-06)
  and its side panel.

  The list has search (FR-10), paging and export (FR-18): the open note as one
  file, or all notes as one .zip, as PDF, Word, Excel or CSV (`Notepad.Export`). Amounts
  (FR-11) are still stored and exported but no longer shown or typed here,
  at the client's request. It is newest first; the sort button can put the notes the
  user pinned on top, then the ones they starred. An Admin sees every note;
  a User sees their own. Which notes are shown, and who may open, change or delete one, is
  decided by `Notepad.Notes`, not here (FR-07, FR-08).

  The open note saves itself: the `RichEditor` hook sends `"autosave"` a
  moment after typing stops and before the user leaves the note. Each save is
  logged with the note (FR-12); each visit to a note is one edit session,
  closed when the user leaves it (`Notepad.Notes.close_edits/2`).

  The address holds the whole state, so Back, Forward and reloading work:

    * `/` – the list, no note open
    * `/notes/new` – the list and a new note
    * `/notes/:id` – the list and that note

  each with `?q=` (the search), `?sort=newest` or `?sort=pinned`, and `?page=`.
  Without a sort the list is in the user's own order once they have dragged a
  note (the `.NoteDrag` hook), and newest first until then. The editor is drawn
  by `NotepadWeb.NotesLive.Editor`, the side panel by
  `NotepadWeb.NotesLive.Panel`.
  """
  use NotepadWeb, :live_view
  require Logger

  alias Notepad.{Authz, Drives, Export, Import, LocalTime, Notes, Registration}
  alias Notepad.Notes.{Content, Note}
  alias NotepadWeb.NotesLive.{Editor, Panel}

  @panel_tabs ~w(outline info history)
  # What a new note is called when it is written without a title.
  @untitled "Untitled note"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_user={@current_user}
      reminder={@registration_reminder}
      verified={@recovery_verified}
      active={:notes}
      title={screen_title(@admin?)}
      bare
    >
      <:actions>
        <%!-- Two plain buttons; on narrow windows, the More menu (.more-menu in osworks-ui.css). --%>
        <div
          id="more-area"
          class="more-area"
          phx-click-away={Layouts.close_menu("more-menu")}
          phx-window-keydown={Layouts.close_menu("more-menu")}
          phx-key="Escape"
        >
          <button
            type="button"
            id="more-menu-toggle"
            class="btn btn-ghost btn-icon more-toggle"
            aria-label="More"
            title="More"
            aria-expanded="false"
            aria-controls="more-menu"
            phx-click={Layouts.toggle_menu("more-menu")}
            phx-keydown={Layouts.leave_menu("more-menu")}
            phx-key="Escape"
          >
            <.icon name="hero-ellipsis-horizontal" class="size-5" />
          </button>
          <div id="more-menu" class="more-menu">
            <.button
              id="import-toggle"
              variant="ghost"
              icon="hero-arrow-up-tray"
              phx-click={Layouts.close_menu("more-menu") |> JS.push("toggle_import")}
              phx-keydown={Layouts.leave_menu("more-menu")}
              phx-key="Escape"
              title="Make a new note from a PDF, Word, Excel or CSV file"
            >
              Import
            </.button>
            <.button
              id="export-toggle"
              variant="ghost"
              icon="hero-arrow-down-tray"
              phx-click={Layouts.close_menu("more-menu") |> JS.push("toggle_export")}
              phx-keydown={Layouts.leave_menu("more-menu")}
              phx-key="Escape"
              title={
                if @note && @note.id,
                  do: "Export the open note to PDF, Word, Excel or CSV",
                  else: "Export all notes to PDF, Word, Excel or CSV"
              }
            >
              Export
            </.button>
          </div>
        </div>
        <.button
          id="new-note"
          variant="primary"
          icon="hero-plus"
          patch={new_path(@q, @sort, @page.page)}
          title="New note (Ctrl+N)"
        >
          New note
        </.button>
      </:actions>

      <div
        id="notes-screen"
        class="notes-layout"
        data-editor-open={@note_key && "true"}
        data-panel={if @panel_open, do: "open", else: "closed"}
        phx-hook=".Shortcuts"
      >
        <section
          id="list-pane"
          class="list-pane"
          aria-label="Notes"
          phx-hook=".NoteDrag"
          data-reorder={@q == "" && "true"}
        >
          <.form
            for={@search_form}
            id="search-form"
            class="list-search"
            phx-change="search"
            phx-submit="search"
          >
            <div class="input-group">
              <.icon name="hero-magnifying-glass" class="input-icon" />
              <input
                type="search"
                name="q"
                id="search-q"
                value={@q}
                class="input"
                placeholder="Search notes"
                aria-label="Search titles and text"
                phx-debounce="300"
                autocomplete="off"
              />
              <.kbd class="hidden sm:inline-flex">Ctrl K</.kbd>
            </div>
          </.form>

          <div class="list-meta">
            <span id="note-count">
              <%= cond do %>
                <% @page.total_count == 0 -> %>
                  No notes
                <% @page.total_count == 1 -> %>
                  1 note
                <% true -> %>
                  {group(@page.total_count)} notes
              <% end %>
              <span :if={@q != ""}>found</span>
            </span>
            <.link
              id="sort-toggle"
              patch={self_path(@note_key, @q, next_sort(@order), 1)}
              class="list-sort"
              data-sort={@order}
              title={sort_title(@order, @own_order)}
            >
              <.icon name="hero-arrows-up-down-micro" class="size-3" />
              {sort_name(@order)}
            </.link>
          </div>

          <div id="notes" class="note-list" phx-update="stream">
            <div id="notes-empty" class="hidden only:block">
              <.empty_state icon={empty_icon(@q)} title={empty_title(@q)}>
                {empty_text(@q)}
              </.empty_state>
            </div>
            <.link
              :for={{dom_id, note} <- @streams.notes}
              id={dom_id}
              patch={note_path(note.id, @q, @sort, @page.page)}
              class="note-row"
              aria-current={note.id == @selected_id && "true"}
              aria-keyshortcuts="Alt+ArrowUp Alt+ArrowDown"
              draggable="false"
              data-note-id={note.id}
            >
              <span class="note-row-title">
                <span :if={note.pinned} class="note-row-mark" title="Pinned">
                  <.icon name="np-pin-solid" class="note-row-pin size-3" />
                  <span class="sr-only">Pinned:</span>
                </span>
                <span class="truncate">{note.title}</span>
                <span :if={note.starred} class="note-row-mark" title="Starred">
                  <.icon name="hero-star-solid" class="note-row-star size-3" />
                  <span class="sr-only">(starred)</span>
                </span>
                <span :if={note.duplicate_of_id} class="note-row-tag">Duplicate</span>
              </span>
              <span class="note-row-time" title={LocalTime.format(note.updated_at)}>
                {LocalTime.short(note.updated_at)}
              </span>
              <span class="note-row-preview">{preview(note.body)}</span>
              <span :if={@admin?} class="note-row-owner">
                <.avatar user={note.owner} size="sm" />
                <span class="truncate">{display_name(note.owner)}</span>
                <Layouts.verified_mark :if={Layouts.verified?(note.owner, @key_holder_id)} />
                <span :if={note.owner_id == @current_user.id} class="shrink-0 text-ink-4">
                  (you)
                </span>
              </span>
            </.link>
          </div>

          <footer :if={@page.total_pages > 1} class="list-foot">
            <.pager
              :if={@page.total_pages > 1}
              page={@page.page}
              total_pages={@page.total_pages}
              path={&self_path(@note_key, @q, @sort, &1)}
            >
              <span class="text-[12px] text-ink-3">
                {first_row(@page)}–{last_row(@page)} of {group(@page.total_count)}
              </span>
            </.pager>
          </footer>
        </section>

        <section class="editor-pane" aria-label="Note">
          <%= if @note_key do %>
            <div class="editor-main">
              <Editor.pane
                note={@note}
                editor_key={@editor_key}
                close_path={list_path(@q, @sort, @page.page)}
                confirm_delete={@confirm_delete}
                conflict={@conflict}
                title_error={@title_error}
                panel_open={@panel_open}
                uploads={@uploads}
                can_delete={@can_delete}
                key_holder_id={@key_holder_id}
              />
            </div>
            <button
              :if={@panel_open}
              type="button"
              class="panel-scrim"
              aria-label="Close the panel"
              tabindex="-1"
              phx-click={JS.dispatch("click", to: "#panel-toggle")}
            ></button>
            <Panel.panel
              note={@note}
              tab={@panel_tab}
              open={@panel_open}
              versions={@streams.versions}
              key_holder_id={@key_holder_id}
            />
          <% else %>
            <Editor.empty />
          <% end %>
        </section>
      </div>

      <Editor.unsaved_dialog />

      <Panel.version_sheet :if={@preview} preview={@preview} can_restore={@can_edit} />

      <.sheet :if={@export_form} id="export-panel" title="Export notes" on_close="close_export">
        <:desc>
          <span id="export-scope">{scope_text(@export_scope, @note_total, @admin?)}</span>
        </:desc>
        <.form for={@export_form} id="export-form" phx-submit="export" phx-change="export_change">
          <fieldset class="export-formats">
            <legend class="field-label">Format</legend>
            <label
              :for={{format, name} <- export_formats()}
              for={"export-format-#{format}"}
              title={
                if format == :pdf && !@pdf_available, do: "Not in this copy of OSNotepad", else: name
              }
              class={[
                "export-format",
                format == :pdf && !@pdf_available && "is-off"
              ]}
            >
              <input
                type="radio"
                id={"export-format-#{format}"}
                name={@export_form[:format].name}
                value={format}
                checked={to_string(@export_form[:format].value) == to_string(format)}
                disabled={format == :pdf && !@pdf_available}
              />
              <.file_icon format={format} class="export-format-icon" />
              <span class="export-format-name">{name}</span>
              <.icon name="hero-check-circle-solid" class="export-format-check" />
            </label>
          </fieldset>
          <p :if={!@pdf_available} id="export-pdf-off" class="export-off">
            PDF is not available in this copy of OSNotepad.
          </p>
          <p id="export-result" class="export-result">
            {result_text(@export_form[:format].value, @export_scope, @note_total)}
          </p>
          <.path_picker field={@export_form[:folder]} label="Save in folder" drives={@drives} />
        </.form>
        <:footer>
          <.button phx-click="close_export" variant="ghost">Cancel</.button>
          <.button
            type="submit"
            form="export-form"
            variant="primary"
            id="export-submit"
            icon={!@exporting && "hero-arrow-down-tray"}
            disabled={@exporting}
          >
            <.icon :if={@exporting} name="hero-arrow-path" class="spin" />
            {if @exporting, do: "Exporting…", else: "Export"}
          </.button>
        </:footer>
      </.sheet>

      <.sheet :if={@import_open} id="import-panel" title="Import a file" on_close="close_import">
        <:desc>Makes a new note from one PDF, Word, Excel or CSV file.</:desc>
        <.form
          for={@import_form}
          id="import-form"
          phx-change="import_change"
          phx-submit="import"
        >
          <%= case @uploads.import.entries do %>
            <% [entry | _] -> %>
              <div id="import-file" class="import-file">
                <.file_icon format={import_format(entry.client_name)} class="import-file-icon" />
                <div class="min-w-0 flex-1">
                  <p class="import-file-name" title={entry.client_name}>{entry.client_name}</p>
                  <p class="import-file-size">{file_size(entry.client_size)}</p>
                </div>
                <.button
                  id="import-remove"
                  variant="ghost"
                  size="sm"
                  square
                  icon="hero-x-mark"
                  phx-click="import_remove"
                  phx-value-ref={entry.ref}
                  disabled={@importing}
                  title="Choose another file"
                />
              </div>
            <% [] -> %>
              <label
                id="import-drop"
                for={@uploads.import.ref}
                class="import-drop"
                phx-drop-target={@uploads.import.ref}
              >
                <.icon name="hero-arrow-up-tray" class="import-drop-icon" />
                <span class="import-drop-title">Choose a file</span>
                <span class="import-drop-hint">or drop it here · up to 20 MB</span>
              </label>
          <% end %>
          <.live_file_input upload={@uploads.import} class="sr-only" />
          <p :if={@import_error} id="import-error" class="import-error" role="alert">
            <.icon name="hero-exclamation-circle-mini" class="size-4 shrink-0" />
            <span>{@import_error}</span>
          </p>
          <div class="import-kinds">
            <p class="field-label">Files you can import</p>
            <ul id="import-kinds">
              <li :for={{format, name} <- export_formats()} class="import-kind">
                <.file_icon format={format} class="import-kind-icon" />
                <span>{name}</span>
              </li>
            </ul>
            <p class="import-hint">
              Word and Excel files are read in the .docx and .xlsx formats. A file exported
              from OSNotepad comes back exactly as it was, with its pictures.
            </p>
          </div>
        </.form>
        <:footer>
          <.button phx-click="close_import" variant="ghost">Cancel</.button>
          <.button
            type="submit"
            form="import-form"
            variant="primary"
            id="import-submit"
            icon={!@importing && "hero-arrow-up-tray"}
            disabled={@importing || @uploads.import.entries == []}
          >
            <.icon :if={@importing} name="hero-arrow-path" class="spin" />
            {if @importing, do: "Importing…", else: "Import"}
          </.button>
        </:footer>
      </.sheet>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".Shortcuts">
        // Keyboard shortcuts on the notes screen:
        //   Ctrl/⌘-K or /   search
        //   Ctrl/⌘-N        new note
        //   Ctrl/⌘-.        show or hide the side panel
        //   Esc             close the note (when it is drawn over the list)
        // Ctrl/⌘-S (save now) is handled by the editor itself.
        //
        // The shortcuts wait while a dialog, sheet or menu is on screen. Some
        // stay in the page while closed (the sign-out dialog sits in a hidden
        // parent), so this checks what is drawn, not only the hidden attribute.
        const OVERLAYS = ".dialog-wrap, .sheet, .rt-menu, .rt-slash, .is-open"
        const overlayShown = () =>
          Array.from(document.querySelectorAll(OVERLAYS)).some(
            (el) => !el.hidden && el.getClientRects().length > 0
          )

        // The key pressed, in lower case, so Caps Lock makes no difference.
        // With a non-Latin keyboard layout (e.key is "л", not "k") the
        // physical key decides instead. Some keydowns (autofill) carry no key.
        const keyOf = (e) => {
          const key = (e.key || "").toLowerCase()
          if (/^[\x20-\x7e]$/.test(key) || key.length > 1) return key
          if (/^Key[A-Z]$/.test(e.code)) return e.code.slice(3).toLowerCase()
          if (e.code === "Period") return "."
          return key
        }

        // Puts the cursor in the search box. False while the box is not on screen.
        const focusSearch = () => {
          const q = document.getElementById("search-q")
          if (getComputedStyle(q).visibility === "hidden") return false
          q.focus()
          q.select()
          return true
        }

        export default {
          mounted() {
            this.onKey = (e) => {
              this.toSearch = false
              const mod = e.ctrlKey || e.metaKey
              const key = keyOf(e)
              const typing =
                e.target instanceof Element &&
                e.target.closest("input, textarea, select, [contenteditable]")
              const overlay = overlayShown()

              if ((mod && key === "k") || (key === "/" && !typing && !mod)) {
                if (overlay) return
                e.preventDefault()
                // On a narrow window the open note covers the list: close it first.
                this.toSearch = !focusSearch()
                if (this.toSearch) document.getElementById("close-editor")?.click()
              } else if (mod && key === "n" && !e.shiftKey) {
                if (overlay) return
                e.preventDefault()
                document.getElementById("new-note").click()
              } else if (mod && key === ".") {
                const toggle = document.getElementById("panel-toggle")
                if (toggle && !overlay) {
                  e.preventDefault()
                  toggle.click()
                }
              } else if (key === "escape" && !overlay) {
                const close = document.getElementById("close-editor")
                if (close && close.offsetParent !== null) {
                  document.activeElement && document.activeElement.blur()
                  close.click()
                }
              }
            }
            window.addEventListener("keydown", this.onKey)
          },
          updated() {
            if (this.toSearch) this.toSearch = !focusSearch()
          },
          destroyed() {
            window.removeEventListener("keydown", this.onKey)
          }
        }
      </script>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".NoteDrag">
        // Dragging a note in the list:
        //   up or down in the list     puts it there (the user's own order)
        //   onto an empty new note     makes that page a duplicate of it
        // Alt-Up and Alt-Down move the focused note from the keyboard.
        //
        // The held note follows the pointer as a card, and the others slide
        // apart to show where it will land. On release the list takes the new
        // order at once; the server's answer then confirms or corrects it.
        //
        // Pointer events, not the browser's drag and drop: the desktop window
        // can take that for itself, and the web views of Linux, Windows and
        // macOS do it differently. A finger scrolls the list as usual.
        //
        // To stay smooth the rows are measured only when a note is picked up
        // and when the list changes. After that everything is drawn once per
        // frame, with transforms, from the numbers in this.drag.
        const START = 5 // px before a press becomes a drag, so a click opens
        const EDGE = 40 // px from the list's edge where it starts scrolling
        const SPEED = 900 // px per second when scrolling fastest
        const EASE = 45 // ms in which a sliding note covers 2/3 of its way
        const LIFT = 16 // px of shadow under the held note
        const GAP = 14 // px between the held note and the drop text

        const root = document.documentElement
        const calm = window.matchMedia("(prefers-reduced-motion: reduce)")

        const inside = (rect, x, y) =>
          x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom

        const layer = (el, name) => {
          el.className = name
          el.setAttribute("aria-hidden", "true")
          document.body.appendChild(el)
          return el
        }

        export default {
          mounted() {
            this.list = this.el.querySelector("#notes")
            this.drag = null // from the press until the last note is at rest

            // The browser would drag the row as a link.
            this.list.addEventListener("dragstart", (e) => e.preventDefault())
            this.list.addEventListener("pointerdown", (e) => this.press(e))
            this.list.addEventListener("keydown", (e) => this.key(e))

            this.onMove = (e) => this.move(e)
            this.onUp = (e) => this.drop(e)
            this.onCancel = () => this.cancel()
            this.onEsc = (e) => {
              if (e.key !== "Escape" || !this.drag || this.drag.phase !== "hold") return
              e.preventDefault()
              e.stopImmediatePropagation()
              this.ignoreClick(false)
              this.settle()
            }
          },

          // The list changed while a note is held or sliding, for example
          // because a save finished. Every note slides on from where it is.
          updated() {
            const d = this.drag
            if (!d || d.phase === "press") return
            const seen = new Map(d.rows.map((row) => [row.id, row.top + row.off]))
            this.measure()
            if (d.from === -1) {
              if (d.phase === "hold") this.ignoreClick(false)
              return this.finish()
            }
            for (const row of d.rows) {
              if (seen.has(row.id)) row.off = seen.get(row.id) - row.top
            }
            if (d.card) d.rows[d.from].off = 0
            this.paint()
          },

          disconnected() {
            this.unlight()
          },

          reconnected() {
            this.moving = false
          },

          destroyed() {
            this.finish()
            this.unlight()
          },

          rows() {
            return Array.from(this.list.querySelectorAll(".note-row"))
          },

          canReorder() {
            return this.el.dataset.reorder === "true"
          },

          press(e) {
            if (e.button !== 0 || e.pointerType === "touch") return
            if (e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return
            const row = e.target.closest(".note-row")
            if (!row) return
            this.finish()
            this.drag = {
              phase: "press", id: row.dataset.noteId, pointer: e.pointerId,
              x0: e.clientX, y0: e.clientY, x: e.clientX, y: e.clientY,
            }
            window.addEventListener("pointermove", this.onMove)
            window.addEventListener("pointerup", this.onUp)
            window.addEventListener("pointercancel", this.onCancel)
            window.addEventListener("blur", this.onCancel)
            window.addEventListener("resize", this.onCancel)
            window.addEventListener("keydown", this.onEsc, true)
          },

          // Stops following the pointer.
          release() {
            root.classList.remove("is-dragging-note")
            window.removeEventListener("pointermove", this.onMove)
            window.removeEventListener("pointerup", this.onUp)
            window.removeEventListener("pointercancel", this.onCancel)
            window.removeEventListener("blur", this.onCancel)
            window.removeEventListener("resize", this.onCancel)
            window.removeEventListener("keydown", this.onEsc, true)
          },

          move(e) {
            const d = this.drag
            if (!d || e.pointerId !== d.pointer) return
            d.x = e.clientX
            d.y = e.clientY
            if (d.phase === "press") {
              if (Math.hypot(d.x - d.x0, d.y - d.y0) < START) return
              this.pickUp()
            }
            e.preventDefault()
          },

          pickUp() {
            const d = this.drag
            this.begin("hold")
            if (d.from === -1) return this.finish()
            // The release is seen even outside the window.
            try { this.el.setPointerCapture(d.pointer) } catch (_) {}
            root.classList.add("is-dragging-note")

            const {el, top, height} = d.rows[d.from]
            const card = el.cloneNode(true)
            for (const node of [card, ...card.querySelectorAll("[id]")]) node.removeAttribute("id")
            card.removeAttribute("href")
            d.card = layer(card, "note-row note-drag-card")
            d.left = d.list.left
            d.top = d.list.top + top - this.list.scrollTop
            d.lift = 0
            card.style.left = `${d.left}px`
            card.style.top = `${d.top}px`
            card.style.width = `${el.offsetWidth}px`
            card.style.height = `${height}px`

            if (d.pane) {
              d.zone = layer(document.createElement("div"), "note-drop-zone")
              d.text = layer(document.createElement("div"), "note-drop-text")
              d.text.textContent = "Drop here to duplicate this note"
              const {width, height} = d.text.getBoundingClientRect()
              d.textSize = {width, height}
            }
            this.aim()
            this.paint()
          },

          begin(phase) {
            const d = this.drag
            Object.assign(d, {phase, rows: [], place: null, over: false, carry: 0, last: null})
            root.classList.add("is-sliding-notes")
            this.measure()
            const tick = (now) => {
              if (this.drag !== d) return
              this.step(now)
              if (this.drag === d) d.frame = requestAnimationFrame(tick)
            }
            d.frame = requestAnimationFrame(tick)
          },

          // Where everything is without the sliding: `top` is a note's place
          // in the list, `off` how far from it the note is drawn.
          measure() {
            const d = this.drag
            const rows = this.rows()
            for (const el of rows) el.style.transform = ""
            d.list = this.list.getBoundingClientRect()
            const scrolled = this.list.scrollTop - d.list.top
            d.rows = rows.map((el) => {
              const r = el.getBoundingClientRect()
              return {el, id: el.dataset.noteId, top: r.top + scrolled, height: r.height, off: 0}
            })
            d.from = d.rows.findIndex((row) => row.id === d.id)
            const pane = this.emptyPage()
            d.pane = pane && pane.getBoundingClientRect()
          },

          // One frame.
          step(now) {
            const d = this.drag
            const ms = d.last === null ? 16 : Math.min(Math.max(now - d.last, 0), 50)
            d.last = now
            if (d.phase === "hold") {
              this.scroll(ms)
              this.aim()
            }

            const part = calm.matches ? 1 : 1 - Math.exp(-ms / EASE)
            d.still = true
            const toward = (at, goal) => {
              const next = at + (goal - at) * part
              if (Math.abs(goal - next) < 0.5) return goal
              d.still = false
              return next
            }
            d.rows.forEach((row, i) => { row.off = toward(row.off, this.goal(i)) })

            if (d.card) {
              d.lift = toward(d.lift, d.phase === "hold" ? LIFT : 0)
              if (d.phase === "settle") {
                const {top, height} = d.rows[d.from]
                const y = d.list.top + top - this.list.scrollTop
                if (y + height <= d.list.top || y >= d.list.bottom) {
                  // Its place is scrolled out of sight.
                  d.card.remove()
                  d.card = null
                } else {
                  d.x = toward(d.x, d.x0)
                  d.y = toward(d.y, d.y0 + y - d.top)
                }
              }
            }
            this.paint()
            if (d.phase === "settle" && d.still) this.finish()
          },

          paint() {
            const d = this.drag
            const held = d.rows[d.from]
            for (const row of d.rows) {
              if (row.drawn === row.off) continue
              row.drawn = row.off
              row.el.style.transform = row.off === 0 ? "" : `translate3d(0, ${row.off}px, 0)`
            }
            // Its own row is the gap. While a release would not move it, the
            // row shows faintly where the note stays.
            const stays = d.phase === "hold" && d.place === null && d.still
            held.el.classList.toggle("is-held", !!d.card)
            held.el.classList.toggle("is-staying", !!d.card && !!stays)
            held.el.classList.toggle("is-moved", !d.card)
            if (d.card) {
              d.card.style.transform = `translate3d(${d.x - d.x0}px, ${d.y - d.y0}px, 0)`
              d.card.style.setProperty("--lift", `${d.lift}px`)
            }
            if (d.zone) {
              d.zone.hidden = d.text.hidden = !d.pane
              d.zone.classList.toggle("is-over", d.over)
              if (d.pane) {
                for (const side of ["left", "top", "width", "height"]) {
                  d.zone.style[side] = `${d.pane[side]}px`
                }
                const {x, y} = this.textPlace()
                d.text.style.transform = `translate3d(${x}px, ${y}px, 0)`
              }
            }
          },

          // The drop text is in the middle of the page. Where the held note
          // would cover it, it goes along under that note instead, or above it
          // at the bottom of the page.
          textPlace() {
            const d = this.drag
            const {pane, textSize: {width, height}} = d
            const x = pane.left + (pane.width - width) / 2
            const y = pane.top + (pane.height - height) / 2
            const held = d.rows[d.from]
            const left = d.left + d.x - d.x0
            const top = d.top + d.y - d.y0
            const right = left + d.list.width
            const bottom = top + held.height
            const covered = x < right + GAP && x + width > left - GAP &&
              y < bottom + GAP && y + height > top - GAP
            if (!d.over && !covered) return {x: Math.round(x), y: Math.round(y)}

            const middle = (left + right - width) / 2
            const most = pane.right - width - GAP
            const below = bottom + GAP
            return {
              x: Math.round(Math.max(pane.left + GAP, Math.min(middle, most))),
              y: Math.round(below + height + GAP > pane.bottom ? top - GAP - height : below),
            }
          },

          // How far note number i slides to make room for the held one.
          goal(i) {
            const {phase, place, from, rows} = this.drag
            if (phase !== "hold" || place === null || i === from) return 0
            if (i < from) return i >= place ? rows[from].height : 0
            return i <= place ? -rows[from].height : 0
          },

          // What a release here would do: d.place is the number of notes that
          // would be above it in the list, d.over the new note's page.
          aim() {
            const d = this.drag
            const {x, y, list, rows, from} = d
            d.place = null
            if (this.canReorder() && this.near()) {
              // A note gives way once the held one covers half of it.
              const top = d.top + y - d.y0 - list.top + this.list.scrollTop
              const bottom = top + rows[from].height
              d.place = rows.filter((row, i) => {
                const middle = row.top + row.height / 2
                return i < from ? top > middle : i > from && bottom > middle
              }).length
            }
            d.over = d.place === null && !!d.pane && inside(d.pane, x, y)
          },

          // Over the list, or just past its top or bottom.
          near() {
            const {x, y, list} = this.drag
            return x >= list.left && x <= list.right &&
              y >= list.top - EDGE && y <= list.bottom + EDGE
          },

          // Near the edges the list scrolls, faster the closer to the edge.
          scroll(ms) {
            const d = this.drag
            const {y, list} = d
            let depth = 0
            if (this.canReorder() && this.near()) {
              if (y < list.top + EDGE) depth = Math.max((y - list.top) / EDGE - 1, -1)
              else if (y > list.bottom - EDGE) depth = Math.min((y - list.bottom) / EDGE + 1, 1)
            }
            if (depth === 0) {
              d.carry = 0
              return
            }
            d.carry += depth * Math.abs(depth) * SPEED * (ms / 1000)
            const whole = Math.trunc(d.carry)
            d.carry -= whole
            if (whole !== 0) this.list.scrollTop += whole
          },

          // The new note's page, while nothing is typed on it.
          emptyPage() {
            const editor = document.querySelector("#note-editor [data-rt-root]")
            if (!editor || editor.dataset.noteId) return null
            const title = editor.querySelector("#note_title")
            const text = editor.querySelector("[data-rt-content]")
            if (!title || title.value.trim() !== "" || !text || !text.dataset.empty) return null
            return document.getElementById("note-editor")
          },

          drop(e) {
            const d = this.drag
            if (!d || e.pointerId !== d.pointer) return
            if (d.phase === "press") return this.finish()
            d.x = e.clientX
            d.y = e.clientY
            this.aim()
            this.ignoreClick(true)
            const {id, place, from, over} = d
            if (over && this.emptyPage()) return this.duplicate(id)
            this.settle()
            if (place === null || place === from) return
            const others = d.rows.filter((row) => row.id !== id)
            if (place < others.length) this.reorder("above", others[place])
            else this.reorder("below", others[place - 1])
          },

          cancel() {
            if (this.drag && this.drag.phase === "hold") {
              this.ignoreClick(false)
              this.settle()
            } else this.finish()
          },

          // The release after a drag is also a click on the row under it. After
          // Esc that release is still to come.
          ignoreClick(released) {
            const stop = (e) => {
              e.preventDefault()
              e.stopImmediatePropagation()
            }
            const done = () => setTimeout(() => window.removeEventListener("click", stop, true), 0)
            window.addEventListener("click", stop, true)
            if (released) done()
            else window.addEventListener("pointerup", done, {once: true})
          },

          // Let go: the note glides to its place, the others close up.
          settle() {
            const d = this.drag
            this.release()
            d.phase = "settle"
            for (const el of [d.zone, d.text]) if (el) el.remove()
            d.zone = d.text = null
          },

          finish() {
            const d = this.drag
            if (!d) return
            this.drag = null
            this.release()
            if (d.phase === "press") return
            cancelAnimationFrame(d.frame)
            for (const el of [d.zone, d.text, d.card]) if (el) el.remove()
            for (const el of this.rows()) {
              el.style.transform = ""
              el.classList.remove("is-held", "is-staying", "is-moved")
            }
            root.classList.remove("is-sliding-notes")
          },

          // Puts the note above or below another one, on the page first and
          // then on the server. If that cannot be reached the old order returns;
          // if it refuses, it sends the list again.
          reorder(side, other) {
            const d = this.drag
            const {el} = d.rows[d.from]
            const before = d.rows.map((row) => row.el)
            const focused = document.activeElement === el
            if (side === "above") other.el.before(el)
            else other.el.after(el)
            if (focused) el.focus({preventScroll: true})
            this.updated()

            return this.pushEvent("move_note", {id: d.id, side, other: other.id}).catch(() => {
              if (before.every((row) => row.isConnected)) this.list.append(...before)
              this.updated()
            })
          },

          // The page stays lit until the duplicate is on it.
          duplicate(id) {
            const zone = this.drag.zone
            this.drag.zone = null
            this.finish()
            this.unlight()
            this.lit = zone
            const done = () => { if (this.lit === zone) this.unlight() }
            this.pushEvent("duplicate_note", {id}).then(done, done)
          },

          unlight() {
            if (this.lit) this.lit.remove()
            this.lit = null
          },

          key(e) {
            if (!e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return
            if (e.key !== "ArrowUp" && e.key !== "ArrowDown") return
            const row = e.target.closest(".note-row")
            if (!row || !this.canReorder()) return
            e.preventDefault()
            if (this.moving || (this.drag && this.drag.phase === "hold")) return
            const up = e.key === "ArrowUp"
            const rows = this.rows()
            const other = rows[rows.indexOf(row) + (up ? -1 : 1)]
            if (!other) return

            this.finish()
            this.drag = {id: row.dataset.noteId}
            this.begin("settle")
            this.moving = true
            const id = row.id
            const beside = this.drag.rows.find((r) => r.el === other)
            this.reorder(up ? "above" : "below", beside).then(() => {
              this.moving = false
              requestAnimationFrame(() => {
                const moved = document.getElementById(id)
                if (moved) moved.focus()
              })
            })
            row.scrollIntoView({block: "nearest"})
          },
        }
      </script>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, session, socket) do
    user = socket.assigns.current_user

    {:ok,
     socket
     |> assign(:admin?, Authz.admin?(user))
     |> assign(:key_holder_id, Registration.key_holder_id())
     |> assign(:list_key, nil)
     |> assign(:rows, [])
     |> assign(:note_total, nil)
     |> assign(:selected_id, nil)
     |> assign(:note_key, nil)
     |> assign(:note, nil)
     |> assign(:editor_key, nil)
     |> assign(:reloads, 0)
     |> assign(:conflict, nil)
     |> assign(title_error: nil)
     |> assign(can_edit: false, can_delete: false)
     |> assign(:confirm_delete, false)
     |> assign(:panel_open, panel_open?(socket, session))
     |> assign(:panel_tab, "outline")
     |> assign(:preview, nil)
     |> assign(:export_form, nil)
     |> assign(:export_scope, :all)
     |> assign(:export_format, if(Export.pdf_available?(), do: "pdf", else: "docx"))
     |> assign(:pdf_available, Export.pdf_available?())
     |> assign(:exporting, false)
     |> assign(:drives, [])
     |> assign(import_open: false, importing: false, import_error: nil)
     |> assign(:import_form, to_form(%{}, as: :import))
     |> stream(:versions, [])
     |> allow_upload(:image,
       accept: ~w(.png .jpg .jpeg .gif .webp),
       max_entries: 1,
       max_file_size: Notes.asset_max_bytes(),
       auto_upload: true,
       progress: &handle_progress/3
     )
     |> allow_upload(:import,
       accept: Import.extensions(),
       max_entries: 1,
       max_file_size: Import.max_bytes()
     )}
  end

  # The side panel starts closed and opens only when the user asks (the
  # panel button). Once opened it stays as the user left it while they move
  # between notes: a cookie, sent with each join (and copied into the session
  # for the first, static render). Sign-in and sign-out clear it.
  defp panel_open?(socket, session) do
    # The browser sends its current choice when it connects; the session
    # copy (from the cookie) draws the first page the same way.
    value =
      (connected?(socket) && get_connect_params(socket)["panel"]) || session["note_panel"]

    value == "open"
  end

  @impl true
  def handle_params(params, _uri, socket) do
    q = params |> Map.get("q", "") |> to_string() |> String.slice(0, 200)
    page = parse_page(params["page"])

    # `sort` is what the address says; without it (nil) the list is in the
    # user's own order if they made one, or else newest first (FR-09).
    sort = if params["sort"] in ~w(newest pinned), do: params["sort"]
    own? = Notes.own_order?(socket.assigns.current_user)
    order = sort || if(own?, do: "mine", else: "newest")

    socket =
      assign(socket,
        q: q,
        sort: sort,
        order: order,
        own_order: own?,
        search_form: to_form(%{"q" => q})
      )

    # The note is opened first: a row drawn again after the list is loaded
    # in the same update would move to the end of the list, so a note opened
    # by its address would show at the bottom.
    with {:ok, socket} <- open(socket, socket.assigns.live_action, params),
         {:ok, socket} <- maybe_load_list(socket, {q, order, page}) do
      {:noreply, socket}
    else
      {:error, :list_forbidden} ->
        {:noreply,
         socket |> put_flash(:error, "You can't see notes.") |> redirect(to: ~p"/login")}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_flash(:error, refusal(reason))
         |> close_note()
         |> push_navigate(to: list_path(q, sort, page))}
    end
  end

  @impl true
  def terminate(_reason, socket) do
    end_session(socket)
    :ok
  end

  defp maybe_load_list(%{assigns: %{list_key: key}} = socket, key), do: {:ok, socket}
  defp maybe_load_list(socket, {q, order, page}), do: load_list(socket, q, order, page)

  # Loads one page of the list. Called when the search, sort or page
  # changes, and after a save that moves the note or changes the totals.
  defp load_list(socket, q, order, page) do
    user = socket.assigns.current_user

    case Notes.list_notes(user, %{"q" => q, "sort" => order, "page" => page}) do
      {:ok, result} ->
        {:ok,
         socket
         |> assign(:list_key, {q, order, page})
         |> assign(:page, Map.delete(result, :entries))
         |> assign(:rows, Enum.map(result.entries, &{&1.id, &1.pinned, &1.starred}))
         |> assign(:note_total, note_total(socket, q, result))
         |> stream(:notes, result.entries, reset: true)}

      {:error, :forbidden} ->
        {:error, :list_forbidden}
    end
  end

  defp reload_list(socket) do
    {q, order, page} = socket.assigns.list_key || {socket.assigns.q, socket.assigns.order, 1}

    case load_list(assign(socket, :note_total, nil), q, order, page) do
      {:ok, socket} -> socket
      {:error, _} -> socket
    end
  end

  # Every note the user can see, whatever the search (the Export sheet says it).
  defp note_total(_socket, "", result), do: result.total_count
  defp note_total(%{assigns: %{note_total: n}}, _q, _result) when is_integer(n), do: n

  defp note_total(socket, _q, _result) do
    case Notes.list_notes(socket.assigns.current_user, %{}, per_page: 1) do
      {:ok, %{total_count: n}} -> n
      {:error, _} -> nil
    end
  end

  # After a save the note moves to the top of the list, or with pinned notes
  # first to the top of its group: pinned notes, then starred ones, then the
  # rest. If it is already there, only its row is drawn again. In the user's
  # own order it stays where they put it.
  defp refresh_row(%{assigns: %{order: "mine"}} = socket, note) do
    if List.keymember?(socket.assigns.rows, note.id, 0),
      do: stream_insert(socket, :notes, note),
      else: socket
  end

  defp refresh_row(socket, note) do
    rows = socket.assigns.rows
    pinned = Enum.count(rows, fn {_, pinned?, _} -> pinned? end)
    starred = Enum.count(rows, fn {_, pinned?, starred?} -> not pinned? and starred? end)

    expected =
      cond do
        socket.assigns.order != "pinned" -> 0
        note.pinned -> 0
        note.starred -> pinned
        true -> pinned + starred
      end

    index = Enum.find_index(rows, fn {id, _, _} -> id == note.id end)

    if socket.assigns.page.page == 1 and index == expected,
      do: stream_insert(socket, :notes, note),
      else: reload_list(socket)
  end

  defp open(socket, :index, _params), do: {:ok, close_note(socket)}

  # The same note again (another list page, or a search): keep what is typed.
  defp open(%{assigns: %{note_key: "new"}} = socket, :new, _params), do: {:ok, socket}

  # A note made here keeps the editor key "new" after its first save, so that
  # the save does not disturb the typing. A new note after it needs another
  # key, or the browser would go on showing the last note's title and text.
  defp open(socket, :new, _params) do
    n = socket.assigns.reloads + 1
    key = if socket.assigns.editor_key, do: "new-r#{n}", else: "new"

    {:ok,
     socket
     |> assign(:reloads, n)
     |> show_note(%Note{pinned: false, starred: false}, "New note", key)}
  end

  defp open(%{assigns: %{note_key: key}} = socket, :edit, %{"id" => key}), do: {:ok, socket}

  defp open(socket, :edit, %{"id" => id}) do
    with {:ok, note} <- Notes.get_note(socket.assigns.current_user, id) do
      {:ok, show_note(socket, note, note.title, to_string(note.id))}
    end
  end

  defp show_note(socket, note, title, editor_key) do
    user = socket.assigns.current_user
    socket = end_session(socket)

    socket
    |> assign(:page_title, title)
    |> assign(:note, note)
    |> assign(:note_key, if(note.id, do: to_string(note.id), else: "new"))
    |> assign(:editor_key, editor_key)
    |> assign(:can_edit, note.id == nil or Authz.can?(user, :edit_note, note))
    |> assign(:can_delete, note.id != nil and Authz.can?(user, :delete_note, note))
    |> assign(conflict: nil, title_error: nil)
    |> assign(confirm_delete: false, preview: nil)
    |> load_tab()
    |> select(note.id)
  end

  defp close_note(socket) do
    socket
    |> end_session()
    |> assign(:page_title, "Notes")
    |> assign(note: nil, note_key: nil, editor_key: nil)
    |> assign(conflict: nil, title_error: nil, preview: nil)
    |> assign(:confirm_delete, false)
    |> select(nil)
  end

  # Leaving a note ends the user's edit session on it. Its saves are already
  # in the activity log.
  defp end_session(%{assigns: %{note: %Note{id: id}, current_user: user}} = socket)
       when not is_nil(id) do
    Notes.close_edits(id, user.id)
    socket
  end

  defp end_session(socket), do: socket

  # Moves the highlight in the list: the rows that change are drawn again.
  defp select(%{assigns: %{selected_id: id}} = socket, id), do: socket

  defp select(socket, id) do
    old = socket.assigns.selected_id
    socket = assign(socket, :selected_id, id)
    visible = MapSet.new(socket.assigns.rows, &elem(&1, 0))

    Enum.reduce([old, id], socket, fn row_id, socket ->
      with true <- row_id != nil and MapSet.member?(visible, row_id),
           {:ok, note} <- Notes.get_note(socket.assigns.current_user, row_id) do
        stream_insert(socket, :notes, note)
      else
        _ -> socket
      end
    end)
  end

  # Draws the open note afresh in the editor (after a restore, or to show
  # someone else's change): a new key makes the editor start over.
  defp reopen(socket, note) do
    n = socket.assigns.reloads + 1

    socket
    |> assign(:reloads, n)
    |> assign(:note, note)
    |> assign(:page_title, note.title)
    |> assign(:editor_key, "#{note.id}-r#{n}")
    |> assign(conflict: nil, title_error: nil, preview: nil)
    |> load_tab()
  end

  @impl true
  def handle_event("autosave", %{"key" => key} = params, %{assigns: %{editor_key: key}} = socket)
      when is_binary(key) do
    attrs = Map.take(params, ["title", "content"])
    new? = socket.assigns.note.id == nil
    untitled? = attrs["title"] |> to_string() |> String.trim() == ""

    cond do
      not socket.assigns.can_edit ->
        {:reply, %{status: "gone"}, socket}

      new? and untitled? and Content.blank?(attrs["content"]) ->
        {:reply, %{status: "empty"}, socket}

      new? and untitled? ->
        create(socket, Map.put(attrs, "title", @untitled))

      new? ->
        create(socket, attrs)

      # Its title was cleared: the note keeps the last one.
      untitled? ->
        save_existing(socket, Map.delete(attrs, "title"))

      true ->
        save_existing(socket, attrs)
    end
  rescue
    # The database could not take the write just now (SQLite busy or locked,
    # a dropped connection). Nothing was saved; the editor keeps the text and
    # tries again, and the reason is in the log.
    error in [Exqlite.Error, DBConnection.ConnectionError, Postgrex.Error] ->
      note_id = socket.assigns.note && socket.assigns.note.id
      Logger.error("autosave of note #{inspect(note_id)} failed: " <> Exception.message(error))
      {:reply, %{status: "retry", message: database_trouble(error)}, socket}
  end

  def handle_event("autosave", _params, socket), do: {:reply, %{status: "stale"}, socket}

  def handle_event("keep_mine", _params, socket) do
    case Notes.get_note(socket.assigns.current_user, socket.assigns.note.id) do
      {:ok, note} ->
        {:noreply,
         socket
         |> assign(note: note, conflict: nil)
         |> push_event("editor:resave", %{key: socket.assigns.editor_key})}

      {:error, reason} ->
        {:noreply, refuse(socket, reason)}
    end
  end

  def handle_event("load_theirs", _params, socket) do
    case Notes.get_note(socket.assigns.current_user, socket.assigns.note.id) do
      {:ok, note} ->
        {:noreply, socket |> reopen(note) |> put_flash(:info, "Showing the latest version.")}

      {:error, reason} ->
        {:noreply, refuse(socket, reason)}
    end
  end

  def handle_event("ask_delete", _params, socket),
    do: {:noreply, assign(socket, :confirm_delete, true)}

  def handle_event("cancel_delete", _params, socket),
    do: {:noreply, assign(socket, :confirm_delete, false)}

  def handle_event("delete", _params, socket) do
    case Notes.delete_note(socket.assigns.current_user, socket.assigns.note.id) do
      {:ok, note} ->
        {:noreply,
         socket
         |> assign(:note, nil)
         |> put_flash(:info, "Deleted “#{note.title}”.")
         |> close_note()
         |> reload_list()
         |> push_patch(to: current_list_path(socket))}

      {:error, reason} ->
        {:noreply, refuse(socket, reason)}
    end
  end

  def handle_event("toggle_panel", _params, socket) do
    {:noreply, socket |> update(:panel_open, &(!&1)) |> load_tab()}
  end

  def handle_event("panel_tab", %{"tab" => tab}, socket) when tab in @panel_tabs do
    {:noreply, socket |> assign(:panel_tab, tab) |> load_tab()}
  end

  def handle_event("panel_tab", _params, socket), do: {:noreply, socket}

  def handle_event("toggle_pin", _params, socket), do: toggle_mark(socket, :pinned)
  def handle_event("toggle_star", _params, socket), do: toggle_mark(socket, :starred)

  # A note was dragged to another place in the list (or moved with Alt and an
  # arrow key). The list then shows the user's own order.
  def handle_event("move_note", %{"id" => id, "side" => side, "other" => other}, socket)
      when side in ["above", "below"] do
    %{current_user: user, order: order, q: q} = socket.assigns
    side = if side == "above", do: :above, else: :below

    # What a search finds is only a part of the list.
    with "" <- q,
         {:ok, above} <- Notes.move_note(user, id, {side, other}, order) do
      page = div(above, socket.assigns.page.per_page) + 1

      {:ok, socket} =
        socket |> assign(sort: nil, order: "mine", own_order: true) |> load_list("", "mine", page)

      {:reply, %{},
       push_patch(socket, to: self_path(socket.assigns.note_key, "", nil, page), replace: true)}
    else
      {:error, reason} ->
        {:reply, %{}, socket |> put_flash(:error, refusal(reason)) |> reload_list()}

      _ ->
        {:reply, %{}, socket}
    end
  end

  # A note was dropped on the empty page of a new note: the page becomes a
  # duplicate of it, saved at once. A note that is saved is never replaced.
  def handle_event(
        "duplicate_note",
        %{"id" => id},
        %{assigns: %{note: %Note{id: nil}, note_key: "new"}} = socket
      ) do
    user = socket.assigns.current_user

    with {:ok, created} <- Notes.duplicate_note(user, id),
         {:ok, note} <- Notes.get_note(user, created.id) do
      {:reply, %{},
       socket
       |> show_note(note, note.title, to_string(note.id))
       |> reload_list()
       |> push_patch(
         to: note_path(note.id, socket.assigns.q, socket.assigns.sort, 1),
         replace: true
       )}
    else
      {:error, reason} when reason in [:forbidden, :not_found] ->
        {:reply, %{}, socket |> put_flash(:error, refusal(reason)) |> reload_list()}

      {:error, message} when is_binary(message) ->
        {:reply, %{}, put_flash(socket, :error, message)}

      {:error, _} ->
        {:reply, %{}, put_flash(socket, :error, "That note could not be duplicated. Try again.")}
    end
  end

  def handle_event("duplicate_note", _params, socket), do: {:reply, %{}, socket}

  def handle_event("show_version", %{"id" => id}, socket) do
    with %Note{id: note_id} when not is_nil(note_id) <- socket.assigns.note,
         {:ok, version} <- Notes.get_version(socket.assigns.current_user, id),
         true <- version.note_id == note_id do
      current? = latest_version_id(socket) == version.id
      {:noreply, assign(socket, :preview, Panel.preview(version, current?))}
    else
      _ -> {:noreply, put_flash(socket, :error, "That version is no longer there.")}
    end
  end

  def handle_event("close_version", _params, socket),
    do: {:noreply, assign(socket, :preview, nil)}

  def handle_event("restore_version", %{"id" => id}, socket) do
    user = socket.assigns.current_user

    with {:ok, _note} <- Notes.restore_version(user, id),
         {:ok, note} <- Notes.get_note(user, socket.assigns.note.id) do
      {:noreply,
       socket
       |> reopen(note)
       |> refresh_row(note)
       |> put_flash(:info, "Restored. The version you replaced is still in the history.")}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        reason = changeset.errors |> Keyword.values() |> Enum.map_join("; ", &elem(&1, 0))

        {:noreply, put_flash(socket, :error, "That version could not be restored. #{reason}")}

      {:error, {:not_saved, _step}} ->
        {:noreply,
         put_flash(socket, :error, "That version could not be restored just now. Try again.")}

      {:error, reason} ->
        {:noreply, refuse(socket, reason)}
    end
  end

  def handle_event("upload_change", _params, socket) do
    case socket.assigns.uploads.image.entries do
      [entry | _] ->
        case upload_errors(socket.assigns.uploads.image, entry) do
          [] ->
            {:noreply, socket}

          [error | _] ->
            {:noreply,
             socket
             |> cancel_upload(:image, entry.ref)
             |> upload_failed(upload_error_text(error))}
        end

      [] ->
        {:noreply, socket}
    end
  end

  def handle_event("noop", _params, socket), do: {:noreply, socket}

  def handle_event("search", %{"q" => q}, socket) do
    q = q |> to_string() |> String.slice(0, 200)

    {:noreply,
     push_patch(socket,
       to: self_path(socket.assigns.note_key, q, socket.assigns.sort, 1),
       replace: true
     )}
  end

  # The topbar button exports the open note as one file; with no note open,
  # every note as one .zip. The open note's own button exports that note.
  def handle_event("toggle_export", _params, socket) do
    if socket.assigns.export_form do
      {:noreply, assign(socket, :export_form, nil)}
    else
      {:noreply, open_export(socket, topbar_scope(socket))}
    end
  end

  def handle_event("export_note", _params, socket) do
    case socket.assigns.note do
      %{id: id} when is_integer(id) -> {:noreply, open_export(socket, {:note, id})}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("close_export", _params, socket) do
    {:noreply, assign(socket, :export_form, nil)}
  end

  def handle_event("export_change", %{"export" => params}, socket) do
    {:noreply,
     socket
     |> assign(:export_form, to_form(params, as: :export))
     |> assign(:export_format, params["format"] || socket.assigns.export_format)}
  end

  def handle_event("export", %{"export" => params}, socket) do
    user = socket.assigns.current_user
    folder = typed_path(params["folder"])
    format = params["format"] || socket.assigns.export_format
    scope = socket.assigns.export_scope

    {:noreply,
     socket
     |> assign(:exporting, true)
     |> start_async(:export, fn ->
       Export.export(user, %{format: format, scope: scope, folder: folder})
     end)}
  end

  def handle_event("toggle_import", _params, socket) do
    if socket.assigns.import_open,
      do: {:noreply, close_import(socket)},
      else: {:noreply, assign(socket, import_open: true, export_form: nil, import_error: nil)}
  end

  def handle_event("close_import", _params, socket), do: {:noreply, close_import(socket)}

  def handle_event("import_change", _params, socket) do
    upload = socket.assigns.uploads.import

    error =
      case {upload_errors(upload), upload.entries} do
        {[error | _], _} ->
          import_error_text(error)

        {[], [entry | _]} ->
          upload |> upload_errors(entry) |> List.first() |> then(&(&1 && import_error_text(&1)))

        _ ->
          nil
      end

    socket =
      case {error, upload.entries} do
        {nil, _} -> socket
        {_, [entry | _]} -> cancel_upload(socket, :import, entry.ref)
        _ -> socket
      end

    {:noreply, assign(socket, :import_error, error)}
  end

  def handle_event("import_remove", %{"ref" => ref}, socket) do
    {:noreply, socket |> cancel_upload(:import, ref) |> assign(:import_error, nil)}
  end

  # The upload's temporary file is removed when it is consumed, so it is
  # copied to a private folder first and read there while the screen stays
  # responsive.
  def handle_event("import", _params, socket) do
    user = socket.assigns.current_user

    files =
      consume_uploaded_entries(socket, :import, fn %{path: path}, entry ->
        dir = Notepad.Export.Files.temp_dir()
        copy = Path.join(dir, "upload")
        File.cp!(path, copy)
        {:ok, %{dir: dir, path: copy, name: entry.client_name}}
      end)

    case files do
      [file | _] ->
        {:noreply,
         socket
         |> assign(importing: true, import_error: nil)
         |> start_async(:import, fn ->
           try do
             Import.import_file(user, %{path: file.path, name: file.name})
           after
             File.rm_rf(file.dir)
           end
         end)}

      [] ->
        {:noreply, assign(socket, :import_error, "Choose a file to import first.")}
    end
  end

  # A new note is saved as soon as there is something in it; the address then
  # names it.
  defp create(socket, attrs) do
    user = socket.assigns.current_user

    with {:ok, created} <- Notes.create_note(user, attrs),
         {:ok, note} <- Notes.get_note(user, created.id) do
      socket =
        socket
        |> assign(:note, note)
        |> assign(:note_key, to_string(note.id))
        |> assign(:page_title, note.title)
        |> assign(:can_delete, Authz.can?(user, :delete_note, note))
        |> assign(title_error: nil)
        |> assign(:selected_id, note.id)
        |> reload_list()
        |> load_tab()
        |> push_patch(
          to: note_path(note.id, socket.assigns.q, socket.assigns.sort, socket.assigns.page.page),
          replace: true
        )

      {:reply, saved_reply(note), socket}
    else
      {:error, %Ecto.Changeset{} = changeset} -> invalid(socket, changeset)
      {:error, {:not_saved, _step}} -> not_saved_reply(socket)
      {:error, reason} -> gone(socket, reason)
    end
  end

  defp save_existing(socket, attrs) do
    user = socket.assigns.current_user
    before = socket.assigns.note

    case Notes.autosave(user, before.id, attrs, before.lock_version) do
      {:ok, %Note{lock_version: same}} when same == before.lock_version ->
        {:reply, saved_reply(before), assign(socket, conflict: nil, title_error: nil)}

      {:ok, updated} ->
        note = %{
          updated
          | owner: before.owner,
            updated_by: user,
            pinned: before.pinned,
            starred: before.starred,
            duplicate_of_title: before.duplicate_of_title
        }

        socket =
          socket
          |> assign(:note, note)
          |> assign(:page_title, note.title)
          |> assign(conflict: nil, title_error: nil)
          |> refresh_row(note)
          |> refresh_tab()

        {:reply, saved_reply(note), socket}

      {:error, {:conflict, by}} ->
        {:reply, %{status: "conflict", by: by}, assign(socket, :conflict, by)}

      {:error, %Ecto.Changeset{} = changeset} ->
        invalid(socket, changeset)

      {:error, {:not_saved, _step}} ->
        not_saved_reply(socket)

      {:error, reason} ->
        gone(socket, reason)
    end
  end

  defp saved_reply(note) do
    %{status: "saved", saved_at: LocalTime.short(note.updated_at), title: note.title}
  end

  # The save was refused: the reply names every reason, in the order the
  # fields are on screen. The text's own reasons are whole sentences
  # (Notepad.Notes.Content.clean/2); other fields get their name in front.
  defp invalid(socket, changeset) do
    title_error = field_error(changeset, :title)

    reasons =
      changeset.errors
      |> Keyword.keys()
      |> Enum.uniq()
      |> Enum.sort_by(&Enum.find_index([:title, :content, :body], fn f -> f == &1 end))
      |> Enum.map(fn
        :content -> field_error(changeset, :content)
        field -> "#{field_label(field)}: #{field_error(changeset, field)}"
      end)

    message =
      case reasons do
        [] -> "Not saved – OSNotepad could not check this change. Try typing again."
        reasons -> "Not saved – " <> Enum.join(reasons, "; ")
      end

    note_id = socket.assigns.note && socket.assigns.note.id
    Logger.warning("autosave of note #{inspect(note_id)} refused: " <> message)

    {:reply, %{status: "invalid", message: message}, assign(socket, title_error: title_error)}
  end

  defp field_label(:title), do: "Title"
  defp field_label(:body), do: "Text"
  defp field_label(field), do: Phoenix.Naming.humanize(field)

  # A step after the note (its history or its log entry) failed and was
  # rolled back: the editor tries again.
  defp not_saved_reply(socket) do
    {:reply, %{status: "retry", message: "Couldn't write the change history – trying again…"},
     socket}
  end

  defp database_trouble(error) do
    if Exception.message(error) =~ ~r/busy|locked/i,
      do: "The database is busy – trying again…",
      else: "Couldn't reach the database – trying again…"
  end

  defp field_error(changeset, field) do
    case Keyword.get_values(changeset.errors, field) do
      [{message, opts} | _] ->
        Regex.replace(~r"%{(\w+)}", message, fn _, key ->
          opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
        end)

      [] ->
        nil
    end
  end

  defp gone(socket, reason) do
    {:reply, %{status: "gone"}, refuse(socket, reason)}
  end

  # The note was deleted or taken away meanwhile: say so and show the list.
  defp refuse(socket, reason) do
    socket
    |> assign(:note, nil)
    |> put_flash(:error, refusal(reason))
    |> close_note()
    |> reload_list()
    |> push_patch(to: current_list_path(socket))
  end

  # The history is read only while its tab is showing.
  defp load_tab(
         %{assigns: %{panel_open: true, panel_tab: "history", note: %Note{id: id}}} = socket
       )
       when not is_nil(id) do
    case Notes.list_versions(socket.assigns.current_user, id) do
      {:ok, versions} -> stream(socket, :versions, Panel.version_rows(versions), reset: true)
      {:error, _} -> socket
    end
  end

  defp load_tab(socket), do: socket

  defp refresh_tab(socket), do: load_tab(socket)

  defp latest_version_id(socket) do
    case Notes.list_versions(socket.assigns.current_user, socket.assigns.note.id) do
      {:ok, [latest | _]} -> latest.id
      _ -> nil
    end
  end

  defp toggle_mark(%{assigns: %{note: %Note{id: id} = note}} = socket, field)
       when not is_nil(id) do
    user = socket.assigns.current_user

    result =
      if field == :pinned, do: Notes.toggle_pin(user, id), else: Notes.toggle_star(user, id)

    case result do
      {:ok, on?} ->
        note = Map.put(note, field, on?)
        socket = assign(socket, :note, note)

        # The row shows the mark; with pinned notes first it also moves.
        {:noreply, reload_list(socket)}

      {:error, reason} ->
        {:noreply, refuse(socket, reason)}
    end
  end

  defp toggle_mark(socket, _field), do: {:noreply, socket}

  defp handle_progress(:image, entry, socket) do
    if entry.done? do
      note = socket.assigns.note
      user = socket.assigns.current_user

      result =
        consume_uploaded_entry(socket, entry, fn %{path: path} ->
          data = File.read!(path)

          case note do
            %Note{id: id} when not is_nil(id) ->
              {:ok, Notes.add_asset(user, id, %{filename: entry.client_name, data: data})}

            _ ->
              {:ok, {:error, "Write something first, then add images."}}
          end
        end)

      case result do
        {:ok, asset} ->
          {:noreply,
           socket
           |> push_event("editor:insert-image", %{
             key: socket.assigns.editor_key,
             src: "/notes/#{asset.note_id}/assets/#{asset.id}",
             alt: asset.filename |> Path.rootname() |> String.slice(0, 200)
           })}

        {:error, reason} when is_binary(reason) ->
          {:noreply, upload_failed(socket, reason)}

        {:error, reason} ->
          {:noreply, refuse(socket, reason)}
      end
    else
      {:noreply, socket}
    end
  end

  defp upload_failed(socket, message) do
    socket
    |> put_flash(:error, message)
    |> push_event("editor:upload-failed", %{key: socket.assigns.editor_key})
  end

  defp upload_error_text(:too_large), do: "Images can be at most 5 MB."
  defp upload_error_text(:not_accepted), do: "Only PNG, JPEG, GIF and WebP images can be added."
  defp upload_error_text(:too_many_files), do: "Add one image at a time."
  defp upload_error_text(_), do: "The image could not be added."

  @impl true
  def handle_async(:export, {:ok, {:ok, %{path: path, count: count}}}, socket) do
    {:noreply,
     socket
     |> assign(exporting: false, export_form: nil)
     |> put_flash(
       :info,
       "Exported #{count} #{if count == 1, do: "note", else: "notes"} to #{path}"
     )}
  end

  def handle_async(:export, {:ok, {:error, reason}}, socket) do
    {:noreply, socket |> assign(:exporting, false) |> put_flash(:error, error_text(reason))}
  end

  def handle_async(:export, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(:exporting, false)
     |> put_flash(:error, "The export failed. Please try again.")}
  end

  def handle_async(:import, {:ok, {:ok, note, cut?}}, socket) do
    message =
      "Imported “#{note.title}” as a new note." <>
        if(cut?,
          do: " The file was longer than a note can hold, so only its first part was imported.",
          else: ""
        )

    {:noreply,
     socket
     |> close_import()
     |> put_flash(:info, message)
     |> reload_list()
     |> push_patch(to: note_path(note.id, socket.assigns.q, socket.assigns.sort, 1))}
  end

  def handle_async(:import, {:ok, {:error, message}}, socket) do
    {:noreply, assign(socket, importing: false, import_error: message)}
  end

  def handle_async(:import, {:exit, _reason}, socket) do
    {:noreply,
     assign(socket,
       importing: false,
       import_error: "The file could not be imported. Please try again."
     )}
  end

  defp close_import(socket) do
    socket =
      Enum.reduce(
        socket.assigns.uploads.import.entries,
        socket,
        &cancel_upload(&2, :import, &1.ref)
      )

    assign(socket, import_open: false, importing: false, import_error: nil)
  end

  defp import_error_text(:too_large), do: "This file is too large to import (the limit is 20 MB)."

  defp import_error_text(:not_accepted),
    do: "OSNotepad can import PDF, Word (.docx), Excel (.xlsx) and CSV files."

  defp import_error_text(:too_many_files), do: "Import one file at a time."
  defp import_error_text(_), do: "The file could not be added. Please choose it again."

  defp import_format(name) do
    case name |> Path.extname() |> String.downcase() do
      ".pdf" -> :pdf
      ".docx" -> :docx
      ".xlsx" -> :xlsx
      _ -> :csv
    end
  end

  defp file_size(bytes) when bytes >= 1_000_000, do: "#{Float.round(bytes / 1_000_000, 1)} MB"
  defp file_size(bytes), do: "#{max(div(bytes + 999, 1000), 1)} KB"

  defp screen_title(true), do: "All notes"
  defp screen_title(false), do: "My notes"

  defp empty_icon(""), do: "hero-document-text"
  defp empty_icon(_), do: "hero-magnifying-glass"

  defp empty_title(""), do: "No notes yet"
  defp empty_title(q), do: "Nothing matches “#{q}”"

  defp empty_text(""), do: "Press New note to write the first one."
  defp empty_text(_), do: "Try fewer or different words."

  defp refusal(:forbidden), do: "You are not allowed to open that note."
  defp refusal(:not_found), do: "That note no longer exists."

  defp error_text(:forbidden), do: "You are not allowed to export notes."
  defp error_text(message) when is_binary(message), do: message

  defp open_export(socket, scope) do
    folder =
      case socket.assigns.export_form do
        nil -> default_folder()
        form -> form[:folder].value || default_folder()
      end

    form = to_form(%{"folder" => folder, "format" => socket.assigns.export_format}, as: :export)

    socket
    |> close_import()
    |> assign(:export_scope, scope)
    |> assign(:export_form, form)
    |> assign(:drives, Drives.list())
  end

  defp topbar_scope(socket) do
    case socket.assigns.note do
      %{id: id} when is_integer(id) -> {:note, id}
      _ -> :all
    end
  end

  defp export_formats do
    [
      {:pdf, "PDF"},
      {:docx, "Word"},
      {:xlsx, "Excel"},
      {:csv, "CSV"}
    ]
  end

  defp scope_text({:note, _id}, _total, _admin?), do: "Saves the open note as one file."

  defp scope_text(:all, total, admin?) do
    whose = if admin?, do: "every note", else: "all your notes"

    case total do
      n when is_integer(n) and n > 0 -> "Saves #{whose} (#{group(n)})."
      _ -> "Saves #{whose}."
    end
  end

  # One note is saved as one file, several as a .zip with a file per note.
  defp result_text(format, scope, total) do
    single? =
      match?({:note, _}, scope) or (scope == :all and total == 1)

    case {to_string(format), single?} do
      {"pdf", true} -> "One PDF file, named after the note."
      {"docx", true} -> "One Word file, named after the note."
      {"xlsx", true} -> "One Excel workbook, named after the note."
      {"csv", true} -> "One CSV file, named after the note."
      {"pdf", false} -> "A .zip file holding one PDF per note."
      {"docx", false} -> "A .zip file holding one Word file per note."
      {"xlsx", false} -> "A .zip file holding one Excel workbook per note."
      {"csv", false} -> "A .zip file holding one CSV file per note."
      _ -> ""
    end
  end

  defp default_folder do
    case Drives.list() do
      [drive | _] -> drive.path
      [] -> Drives.home() || ""
    end
  end

  defp parse_page(nil), do: 1

  defp parse_page(page) do
    case Integer.parse(to_string(page)) do
      {n, ""} when n > 1 -> n
      _ -> 1
    end
  end

  defp query(q, sort, page) do
    Enum.filter(
      [q != "" && {"q", q}, sort && {"sort", sort}, page > 1 && {"page", page}],
      & &1
    )
  end

  defp current_list_path(socket) do
    page = if socket.assigns[:page], do: socket.assigns.page.page, else: 1
    list_path(socket.assigns.q, socket.assigns.sort, page)
  end

  defp list_path(q, sort, page) do
    case query(q, sort, page) do
      [] -> ~p"/"
      query -> ~p"/?#{query}"
    end
  end

  defp new_path(q, sort, page) do
    case query(q, sort, page) do
      [] -> ~p"/notes/new"
      query -> ~p"/notes/new?#{query}"
    end
  end

  defp note_path(id, q, sort, page) do
    case query(q, sort, page) do
      [] -> ~p"/notes/#{id}"
      query -> ~p"/notes/#{id}?#{query}"
    end
  end

  # The current screen with another search, sort or page: the open note
  # stays open.
  defp self_path("new", q, sort, page), do: new_path(q, sort, page)
  defp self_path(nil, q, sort, page), do: list_path(q, sort, page)
  defp self_path(id, q, sort, page), do: note_path(id, q, sort, page)

  # The sort button goes from newest first to pinned first, and back to the
  # start: the user's own order if they made one, which newest first follows.
  defp next_sort("mine"), do: "newest"
  defp next_sort("newest"), do: "pinned"
  defp next_sort("pinned"), do: nil

  defp sort_name("mine"), do: "My order"
  defp sort_name("pinned"), do: "Pinned first"
  defp sort_name(_), do: "Newest first"

  defp sort_title("mine", _own?), do: "Sort newest first"
  defp sort_title("pinned", true), do: "Show the notes in the order you gave them"
  defp sort_title("pinned", false), do: "Sort newest first"
  defp sort_title(_, _own?), do: "Put pinned, then starred notes first"

  defp first_row(%{total_count: 0}), do: 0
  defp first_row(page), do: (page.page - 1) * page.per_page + 1

  defp last_row(page), do: min(page.page * page.per_page, page.total_count)

  defp group(n), do: n |> Integer.to_string() |> Editor.group()

  defp preview(""), do: "No text"
  defp preview(nil), do: "No text"

  defp preview(body) do
    body |> String.slice(0, 160) |> String.replace(~r/\s+/, " ")
  end
end
