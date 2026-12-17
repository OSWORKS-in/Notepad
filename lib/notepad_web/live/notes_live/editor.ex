defmodule NotepadWeb.NotesLive.Editor do
  @moduledoc """
  The editor pane of the notes screen: writing a new note, and editing or
  deleting an existing one (FR-06).

  The pane only draws; `NotepadWeb.NotesLive` handles its events, and every
  load, save and delete goes through `Notepad.Notes`, which checks the
  signed-in user's permission in the backend (FR-07, FR-08).

  There is no autosave: every save writes an audit entry with the old and new
  values (FR-12), so saving stays a deliberate act (the Save button or
  Ctrl/⌘-S). Leaving with unsaved edits asks first (the `.UnsavedGuard` hook).
  """
  use NotepadWeb, :html

  alias Notepad.{LocalTime, Money}

  attr :form, :any, required: true
  attr :note, :any, required: true
  attr :live_action, :atom, required: true
  attr :dirty?, :boolean, required: true
  attr :saved_at, :any, required: true
  attr :confirm_delete, :boolean, required: true
  attr :close_path, :string, required: true

  def pane(assigns) do
    ~H"""
    <header class="editor-head">
      <.icon name="hero-pencil-square" class="size-4" />
      <span class="flex-1 truncate">
        {if @live_action == :new, do: "New note", else: "Edit note"}
      </span>
      <.button
        id="close-editor"
        variant="ghost"
        size="sm"
        square
        icon="hero-x-mark"
        aria-label="Close"
        title="Close (Esc)"
        patch={@close_path}
      />
    </header>

    <.form
      for={@form}
      id="note-form"
      class="editor-form"
      phx-change="validate"
      phx-submit="save"
      phx-hook=".UnsavedGuard"
      data-note-key={@note.id || "new"}
      data-saved-at={@saved_at && DateTime.to_unix(@saved_at, :millisecond)}
    >
      <div class="editor-scroll">
        <div class="editor-inner">
          <.input
            field={@form[:title]}
            class="editor-title"
            wrapper_class="mb-0! gap-1!"
            maxlength="200"
            placeholder="Untitled note"
            aria-label="Title"
            autocomplete="off"
            autofocus={@live_action == :new}
            phx-debounce="300"
            required
          />

          <div class="editor-meta">
            <.amount_field field={@form[:amount]} />
            <span :if={@note.id} class="inline-flex items-center gap-1.5">
              <.avatar name={@note.owner.username} size="sm" />
              {@note.owner.username}
            </span>
            <span :if={@note.id} title={"Last changed " <> LocalTime.format(@note.updated_at)}>
              Edited {LocalTime.short(@note.updated_at)}
            </span>
          </div>

          <.input
            field={@form[:body]}
            type="textarea"
            class="editor-body"
            wrapper_class="mb-0!"
            placeholder="Start writing…"
            aria-label="Note"
            phx-debounce="500"
            phx-hook=".AutoGrow"
          />
        </div>
      </div>

      <footer class="editor-foot">
        <.button
          type="submit"
          variant="primary"
          id="save-note"
          icon="hero-check"
          title="Save (Ctrl+S)"
        >
          {if @live_action == :new, do: "Save note", else: "Save"}
        </.button>
        <.save_state dirty?={@dirty?} saved_at={@saved_at} new?={@live_action == :new} />

        <span class="ml-auto hidden text-[12px] text-ink-4 tabular sm:inline" id="body-count">
          {body_length(@form)} / 1,00,000
        </span>

        <div :if={@note.id} class="relative">
          <.button
            id="details-toggle"
            variant="ghost"
            size="sm"
            square
            icon="hero-information-circle"
            aria-label="Details"
            title="Details"
            phx-click={JS.toggle(to: "#note-details", in: "fade-in", out: "fade-out")}
          />
          <div
            id="note-details"
            class="popover right-0 bottom-10 hidden"
            phx-click-away={JS.hide(to: "#note-details")}
          >
            <.list>
              <:item title="Owner">{@note.owner.username}</:item>
              <:item title="Amount">
                <span class="tabular">
                  {if @note.amount_paise, do: Money.format(@note.amount_paise), else: "–"}
                </span>
              </:item>
              <:item title="Created">{LocalTime.format(@note.inserted_at)}</:item>
              <:item title="Last changed">{LocalTime.format(@note.updated_at)}</:item>
            </.list>
          </div>
        </div>

        <.button
          :if={@note.id}
          id="delete-note"
          variant="danger-ghost"
          size="sm"
          square
          icon="hero-trash"
          aria-label="Delete note"
          title="Delete note"
          phx-click="ask_delete"
        />
      </footer>
    </.form>

    <.dialog
      :if={@confirm_delete}
      id="delete-dialog"
      title="Delete this note?"
      on_close="cancel_delete"
    >
      <strong class="font-semibold text-ink">“{@note.title}”</strong>
      will be deleted. It can only be brought back from a backup.
      <:actions>
        <.button phx-click="cancel_delete" id="cancel-delete">Keep it</.button>
        <.button
          variant="danger"
          phx-click="delete"
          id="confirm-delete"
          phx-disable-with="Deleting…"
        >
          Delete
        </.button>
      </:actions>
    </.dialog>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".AutoGrow">
      // The note's text box grows with its text, so the pane scrolls as one page.
      export default {
        mounted() {
          this.resize = () => {
            this.el.style.height = "auto"
            this.el.style.height = Math.max(this.el.scrollHeight, 320) + "px"
          }
          this.el.addEventListener("input", this.resize)
          this.resize()
        },
        updated() { this.resize() }
      }
    </script>

    <script :type={Phoenix.LiveView.ColocatedHook} name=".UnsavedGuard">
      // Asks before leaving a note with unsaved changes (FR-06). It compares the
      // form with a snapshot taken when the note was opened or last saved.
      //
      // Only in-app navigation is guarded (links and Back / Forward, through
      // LiveView's cancelable phx:before-navigate). Server-side moves, such as
      // the idle sign-out (FR-04), are never held up.
      export default {
        mounted() {
          this.key = this.el.dataset.noteKey
          this.savedAt = this.el.dataset.savedAt
          this.snap = this.serialize()

          this.onBeforeNavigate = (e) => {
            if (this.bypass || !this.dirty()) return
            const target = new URL(e.detail.href, window.location.href)
            // Same note, other list page or search: the form stays open.
            if (target.pathname === window.location.pathname) return
            e.preventDefault()
            this.ask(e.detail)
          }
          window.addEventListener("phx:before-navigate", this.onBeforeNavigate)
        },
        updated() {
          // The title's autofocus works only when the form is first drawn. When
          // the editor moves from an open note to a new one, the form is kept
          // and redrawn, so put the cursor in the title here.
          if (this.el.dataset.noteKey === "new" && this.key !== "new") {
            this.el.querySelector("[name='note[title]']")?.focus()
          }
          if (this.el.dataset.noteKey !== this.key || this.el.dataset.savedAt !== this.savedAt) {
            this.key = this.el.dataset.noteKey
            this.savedAt = this.el.dataset.savedAt
            this.snap = this.serialize()
          }
        },
        destroyed() {
          window.removeEventListener("phx:before-navigate", this.onBeforeNavigate)
          this.closeDialog()
        },
        serialize() {
          const data = new FormData(this.el)
          return JSON.stringify(["title", "amount", "body"].map(k => data.get(`note[${k}]`) || ""))
        },
        dirty() { return this.serialize() !== this.snap },
        ask(detail) {
          const dialog = document.getElementById("unsaved-dialog")
          if (!dialog) return
          dialog.hidden = false
          const keep = dialog.querySelector("#unsaved-keep")
          const discard = dialog.querySelector("#unsaved-discard")
          keep.focus()
          this.closeDialog = () => {
            dialog.hidden = true
            keep.onclick = discard.onclick = dialog.onkeydown = null
            this.closeDialog = () => {}
          }
          keep.onclick = () => this.closeDialog()
          dialog.onkeydown = (e) => { if (e.key === "Escape") this.closeDialog() }
          discard.onclick = () => {
            this.closeDialog()
            this.bypass = true
            if (detail.patch) this.js().patch(detail.href)
            else this.js().navigate(detail.href)
            setTimeout(() => { this.bypass = false }, 0)
          }
        },
        closeDialog() {}
      }
    </script>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true

  defp amount_field(assigns) do
    field = assigns.field
    errors = if used_input?(field), do: field.errors, else: []
    assigns = assign(assigns, :errors, Enum.map(errors, &translate_error/1))

    ~H"""
    <div class="flex flex-col gap-1">
      <label
        class={["amount-chip", @errors != [] && "input-error"]}
        title="Amount in rupees (optional)"
      >
        <span aria-hidden="true">₹</span>
        <input
          type="text"
          id={@field.id}
          name={@field.name}
          value={@field.value}
          inputmode="decimal"
          autocomplete="off"
          placeholder="0.00"
          aria-label="Amount in rupees (optional)"
          aria-invalid={@errors != [] && "true"}
          phx-debounce="300"
        />
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  attr :dirty?, :boolean, required: true
  attr :saved_at, :any, required: true
  attr :new?, :boolean, required: true

  defp save_state(assigns) do
    ~H"""
    <span id="save-state" class="save-state" aria-live="polite">
      <%= cond do %>
        <% @dirty? -> %>
          <span class="save-state-dot" aria-hidden="true"></span> Unsaved changes
        <% @saved_at -> %>
          <span class="save-state-saved inline-flex items-center gap-1">
            <.icon name="hero-check-circle-mini" class="size-4" /> Saved {LocalTime.short(@saved_at)}
          </span>
        <% @new? -> %>
          <span class="hidden sm:inline">
            <.kbd>Ctrl</.kbd>
            <.kbd>S</.kbd>
            to save
          </span>
        <% true -> %>
          <span></span>
      <% end %>
    </span>
    """
  end

  @doc "The empty editor pane, shown on wide windows when no note is open."
  attr :new_path, :string, required: true

  def empty(assigns) do
    ~H"""
    <.empty_state id="editor-empty" icon="hero-pencil-square" title="No note open" class="h-full">
      Pick a note from the list, or start a new one.
      <:actions>
        <.button variant="primary" icon="hero-plus" patch={@new_path}>New note</.button>
      </:actions>
    </.empty_state>
    <p class="-mt-10 pb-10 text-center text-[12px] text-ink-4">
      <.kbd>Ctrl</.kbd>
      <.kbd>N</.kbd>
      new note ·
      <.kbd>Ctrl</.kbd>
      <.kbd>K</.kbd>
      search
    </p>
    """
  end

  @doc "The \"Leave without saving?\" dialog the `.UnsavedGuard` hook opens."
  def unsaved_dialog(assigns) do
    ~H"""
    <div id="unsaved-dialog" class="dialog-wrap" phx-update="ignore" hidden>
      <div
        class="dialog"
        role="alertdialog"
        aria-modal="true"
        aria-labelledby="unsaved-title"
      >
        <div class="dialog-body">
          <div class="dialog-icon dialog-icon-warn">
            <.icon name="hero-exclamation-triangle" />
          </div>
          <div class="min-w-0 flex-1">
            <h2 id="unsaved-title" class="dialog-title">Leave without saving?</h2>
            <p class="dialog-text">This note has changes that are not saved yet.</p>
          </div>
        </div>
        <div class="dialog-foot">
          <button type="button" id="unsaved-discard" class="btn btn-danger-ghost">
            Discard changes
          </button>
          <button type="button" id="unsaved-keep" class="btn btn-primary">Keep editing</button>
        </div>
      </div>
    </div>
    """
  end

  @doc "The number of characters in the note's text, with Indian digit grouping."
  def body_length(form) do
    (form[:body].value || "")
    |> to_string()
    |> String.length()
    |> Integer.to_string()
    |> group()
  end

  @doc """
  Indian digit grouping: `group("100000")` is `"1,00,000"`.

      iex> NotepadWeb.NotesLive.Editor.group("1234567")
      "12,34,567"
  """
  def group(digits) when byte_size(digits) <= 3, do: digits

  def group(digits) do
    {head, last3} = String.split_at(digits, -3)

    head
    |> String.reverse()
    |> String.graphemes()
    |> Enum.chunk_every(2)
    |> Enum.map(&Enum.join/1)
    |> Enum.join(",")
    |> String.reverse()
    |> Kernel.<>("," <> last3)
  end
end
