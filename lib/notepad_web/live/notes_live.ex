defmodule NotepadWeb.NotesLive do
  @moduledoc """
  The notes screen: the list of notes (FR-09) beside the open note (FR-06).

  The list has search (FR-10), paging, the totals of the amounts and CSV
  export (FR-18). An Admin sees every note; a User sees their own. Which notes
  are shown, and who may open, change or delete one, is decided by
  `Notepad.Notes`, not here (FR-07, FR-08).

  The address holds the whole state, so Back, Forward and reloading work:

    * `/` – the list, no note open
    * `/notes/new` – the list and a new note
    * `/notes/:id` – the list and that note

  each with `?q=` (the search) and `?page=`. The editor pane is drawn by
  `NotepadWeb.NotesLive.Editor`.
  """
  use NotepadWeb, :live_view

  alias Notepad.{Authz, Drives, Export, LocalTime, Money, Notes, Repo}
  alias Notepad.Notes.Note
  alias NotepadWeb.NotesLive.Editor

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_user={@current_user}
      active={:notes}
      title={if @admin?, do: "All notes", else: "My notes"}
      note_count={@note_total}
      bare
    >
      <:actions>
        <.button
          id="export-toggle"
          variant="ghost"
          icon="hero-arrow-down-tray"
          phx-click="toggle_export"
          title="Export to a CSV file"
        >
          <span class="hidden sm:inline">Export</span>
        </.button>
        <.button
          id="new-note"
          variant="primary"
          icon="hero-plus"
          patch={new_path(@q, @page.page)}
          title="New note (Ctrl+N)"
        >
          New note
        </.button>
      </:actions>

      <div
        id="notes-screen"
        class="notes-layout"
        data-editor-open={@note_key && "true"}
        phx-hook=".Shortcuts"
      >
        <section class="list-pane" aria-label="Notes">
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
            <span>Newest first</span>
          </div>

          <div id="notes" class="note-list" phx-update="stream">
            <div id="notes-empty" class="hidden only:block">
              <.empty_state
                icon={if @q == "", do: "hero-document-text", else: "hero-magnifying-glass"}
                title={if @q == "", do: "No notes yet", else: "Nothing matches “#{@q}”"}
              >
                {if @q == "",
                  do: "Press New note to write the first one.",
                  else: "Try fewer or different words."}
              </.empty_state>
            </div>
            <.link
              :for={{dom_id, note} <- @streams.notes}
              id={dom_id}
              patch={note_path(note.id, @q, @page.page)}
              class="note-row"
              aria-current={note.id == @selected_id && "true"}
            >
              <span class="note-row-title">{note.title}</span>
              <span class="note-row-amount">{Money.format(note.amount_paise)}</span>
              <span class="note-row-preview">{preview(note.body)}</span>
              <span class="note-row-time" title={LocalTime.format(note.updated_at)}>
                {LocalTime.short(note.updated_at)}
              </span>
              <span :if={@admin?} class="note-row-owner">
                <.avatar name={note.owner.username} size="sm" />
                {note.owner.username}
                <span :if={note.owner_id == @current_user.id} class="text-ink-4">(you)</span>
              </span>
            </.link>
          </div>

          <footer class="list-foot">
            <dl id="totals" class="list-totals">
              <div :if={@page.total_pages > 1}>
                <dt>This page</dt>
                <dd id="page-total">{Money.format(@page.page_total_paise)}</dd>
              </div>
              <div>
                <dt>
                  {if @page.total_pages > 1,
                    do: "All #{group(@page.total_count)} notes",
                    else: "Total"}
                </dt>
                <dd id="grand-total">{Money.format(@page.total_paise)}</dd>
              </div>
            </dl>
            <.pager
              :if={@page.total_pages > 1}
              page={@page.page}
              total_pages={@page.total_pages}
              path={&self_path(@note_key, @q, &1)}
            >
              <span class="text-[12px] text-ink-3">
                {first_row(@page)}–{last_row(@page)} of {group(@page.total_count)}
              </span>
            </.pager>
          </footer>
        </section>

        <.link
          :if={@note_key}
          patch={list_path(@q, @page.page)}
          class="scrim editor-scrim"
          aria-label="Close the note"
          tabindex="-1"
        ></.link>

        <section class="editor-pane" aria-label="Note">
          <%= if @note_key do %>
            <Editor.pane
              form={@form}
              note={@note}
              live_action={@live_action}
              dirty?={@dirty?}
              saved_at={@saved_at}
              confirm_delete={@confirm_delete}
              close_path={list_path(@q, @page.page)}
            />
          <% else %>
            <Editor.empty new_path={new_path(@q, @page.page)} />
          <% end %>
        </section>
      </div>

      <Editor.unsaved_dialog />

      <.sheet :if={@export_form} id="export-panel" title="Export to CSV" on_close="toggle_export">
        <:desc>
          Saves {if @admin?, do: "every note", else: "all your notes"} as a CSV file that Excel or LibreOffice can open.
        </:desc>
        <.form for={@export_form} id="export-form" phx-submit="export" phx-change="export_change">
          <.path_picker field={@export_form[:folder]} label="Save in folder" drives={@drives} />
        </.form>
        <:footer>
          <.button phx-click="toggle_export" variant="ghost">Cancel</.button>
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

      <script :type={Phoenix.LiveView.ColocatedHook} name=".Shortcuts">
        // Keyboard shortcuts on the notes screen:
        //   Ctrl/⌘-K or /   search
        //   Ctrl/⌘-N        new note
        //   Ctrl/⌘-S        save the open note
        //   Esc             close the note (when it is drawn over the list)
        export default {
          mounted() {
            this.onKey = (e) => {
              const mod = e.ctrlKey || e.metaKey
              const key = e.key.toLowerCase()
              const typing = e.target.closest("input, textarea, select, [contenteditable]")
              const overlay = document.querySelector(".dialog-wrap:not([hidden]), .sheet")

              if ((mod && key === "k") || (key === "/" && !typing && !mod)) {
                if (overlay) return
                e.preventDefault()
                const q = document.getElementById("search-q")
                q.focus()
                q.select()
              } else if (mod && key === "n" && !e.shiftKey) {
                if (overlay) return
                e.preventDefault()
                // Leave the field first: LiveView keeps a focused field's text.
                document.activeElement && document.activeElement.blur()
                document.getElementById("new-note").click()
              } else if (mod && key === "s") {
                e.preventDefault()
                const form = document.getElementById("note-form")
                if (form && !overlay) form.requestSubmit()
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
          destroyed() {
            window.removeEventListener("keydown", this.onKey)
          }
        }
      </script>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:admin?, Authz.admin?(socket.assigns.current_user))
     |> assign(:list_key, nil)
     |> assign(:visible_ids, MapSet.new())
     |> assign(:note_total, nil)
     |> assign(:selected_id, nil)
     |> assign(:note_key, nil)
     |> assign(:note, nil)
     |> assign(:form, nil)
     |> assign(:dirty?, false)
     |> assign(:saved_at, nil)
     |> assign(:confirm_delete, false)
     |> assign(:export_form, nil)
     |> assign(:exporting, false)
     |> assign(:drives, [])}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    q = params |> Map.get("q", "") |> to_string() |> String.slice(0, 200)
    page = parse_page(params["page"])
    socket = assign(socket, q: q, search_form: to_form(%{"q" => q}))

    with {:ok, socket} <- maybe_load_list(socket, {q, page}),
         {:ok, socket} <- open(socket, socket.assigns.live_action, params) do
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
         |> push_navigate(to: list_path(q, page))}
    end
  end

  # ── The list ──────────────────────────────────────────────────────────

  defp maybe_load_list(%{assigns: %{list_key: key}} = socket, key), do: {:ok, socket}
  defp maybe_load_list(socket, {q, page}), do: load_list(socket, q, page)

  # Loads one page of the list. Called when the search or the page changes,
  # and after a save or delete, since the order and the totals change.
  defp load_list(socket, q, page) do
    user = socket.assigns.current_user

    case Notes.list_notes(user, %{"q" => q, "page" => page}) do
      {:ok, result} ->
        {:ok,
         socket
         |> assign(:list_key, {q, page})
         |> assign(:page, Map.delete(result, :entries))
         |> assign(:visible_ids, MapSet.new(result.entries, & &1.id))
         |> assign(:note_total, note_total(socket, q, result))
         |> stream(:notes, result.entries, reset: true)}

      {:error, :forbidden} ->
        {:error, :list_forbidden}
    end
  end

  defp reload_list(socket) do
    {q, page} = socket.assigns.list_key || {socket.assigns.q, 1}

    case load_list(assign(socket, :note_total, nil), q, page) do
      {:ok, socket} -> socket
      {:error, _} -> socket
    end
  end

  # The number beside Notes in the sidebar: every note the user can see,
  # whatever the search.
  defp note_total(_socket, "", result), do: result.total_count
  defp note_total(%{assigns: %{note_total: n}}, _q, _result) when is_integer(n), do: n

  defp note_total(socket, _q, _result) do
    case Notes.list_notes(socket.assigns.current_user, %{}, per_page: 1) do
      {:ok, %{total_count: n}} -> n
      {:error, _} -> nil
    end
  end

  # ── The open note ─────────────────────────────────────────────────────

  defp open(socket, :index, _params), do: {:ok, close_note(socket)}

  # The same note again (another list page, or a search): keep what is typed.
  defp open(%{assigns: %{note_key: "new"}} = socket, :new, _params), do: {:ok, socket}

  defp open(socket, :new, _params) do
    {:ok, show_note(socket, %Note{}, "New note")}
  end

  defp open(%{assigns: %{note_key: key}} = socket, :edit, %{"id" => key}), do: {:ok, socket}

  defp open(socket, :edit, %{"id" => id}) do
    with {:ok, note} <- Notes.get_note(socket.assigns.current_user, id) do
      {:ok, show_note(socket, note, note.title)}
    end
  end

  defp show_note(socket, note, title) do
    socket
    |> assign(:page_title, title)
    |> assign(:note, note)
    |> assign(:note_key, if(note.id, do: to_string(note.id), else: "new"))
    |> assign(:form, to_form(Notes.change_note(note)))
    |> assign(dirty?: false, saved_at: nil, confirm_delete: false)
    |> select(note.id)
  end

  defp close_note(socket) do
    socket
    |> assign(:page_title, "Notes")
    |> assign(note: nil, note_key: nil, form: nil)
    |> assign(dirty?: false, saved_at: nil, confirm_delete: false)
    |> select(nil)
  end

  # Moves the highlight in the list: the rows that change are drawn again.
  defp select(%{assigns: %{selected_id: id}} = socket, id), do: socket

  defp select(socket, id) do
    old = socket.assigns.selected_id
    socket = assign(socket, :selected_id, id)

    Enum.reduce([old, id], socket, fn row_id, socket ->
      with true <- row_id != nil and MapSet.member?(socket.assigns.visible_ids, row_id),
           {:ok, note} <- Notes.get_note(socket.assigns.current_user, row_id) do
        stream_insert(socket, :notes, note)
      else
        _ -> socket
      end
    end)
  end

  # ── Events ────────────────────────────────────────────────────────────

  @impl true
  def handle_event("search", %{"q" => q}, socket) do
    q = q |> to_string() |> String.slice(0, 200)
    {:noreply, push_patch(socket, to: self_path(socket.assigns.note_key, q, 1), replace: true)}
  end

  def handle_event("validate", %{"note" => params}, socket) do
    changeset = Notes.change_note(socket.assigns.note, params)

    {:noreply,
     socket
     |> assign(:form, to_form(changeset, action: :validate))
     |> assign(:dirty?, dirty?(changeset))}
  end

  def handle_event("save", %{"note" => params}, socket) do
    params = Map.take(params, ["title", "body", "amount"])
    user = socket.assigns.current_user

    case socket.assigns.live_action do
      :new ->
        saved(socket, Notes.create_note(user, params), "Note saved.")

      :edit ->
        saved(socket, Notes.update_note(user, socket.assigns.note.id, params), "Changes saved.")

      :index ->
        {:noreply, socket}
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
         |> put_flash(:info, "Deleted “#{note.title}”.")
         |> close_note()
         |> reload_list()
         |> push_patch(to: list_path(socket.assigns.q, socket.assigns.page.page))}

      {:error, reason} ->
        {:noreply, refuse(socket, reason)}
    end
  end

  def handle_event("toggle_export", _params, socket) do
    form =
      if socket.assigns.export_form,
        do: nil,
        else: to_form(%{"folder" => default_folder()}, as: :export)

    {:noreply, socket |> assign(:export_form, form) |> assign(:drives, Drives.list())}
  end

  def handle_event("export_change", %{"export" => params}, socket) do
    {:noreply, assign(socket, :export_form, to_form(params, as: :export))}
  end

  def handle_event("export", %{"export" => %{"folder" => folder}}, socket) do
    user = socket.assigns.current_user
    folder = String.trim(folder)

    {:noreply,
     socket
     |> assign(:exporting, true)
     |> start_async(:export, fn -> Export.export_notes(user, folder) end)}
  end

  defp saved(socket, {:ok, note}, message) do
    note = Repo.preload(note, :owner, force: true)
    new? = socket.assigns.live_action == :new

    socket =
      socket
      |> put_flash(:info, message)
      |> assign(:note, note)
      |> assign(:note_key, to_string(note.id))
      |> assign(:page_title, note.title)
      |> assign(:form, to_form(Notes.change_note(note)))
      |> assign(dirty?: false, saved_at: DateTime.utc_now(), confirm_delete: false)
      |> reload_list()
      |> assign(:selected_id, note.id)

    socket =
      if new?,
        do:
          push_patch(socket, to: note_path(note.id, socket.assigns.q, socket.assigns.page.page)),
        else: socket

    {:noreply, socket}
  end

  defp saved(socket, {:error, %Ecto.Changeset{} = changeset}, _message) do
    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  defp saved(socket, {:error, reason}, _message), do: {:noreply, refuse(socket, reason)}

  # The note was deleted or taken away meanwhile: say so and show the list.
  defp refuse(socket, reason) do
    socket
    |> put_flash(:error, refusal(reason))
    |> close_note()
    |> reload_list()
    |> push_patch(to: list_path(socket.assigns.q, socket.assigns.page.page))
  end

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

  # ── Helpers ───────────────────────────────────────────────────────────

  defp dirty?(changeset) do
    changeset.changes |> Map.take([:title, :body, :amount]) |> map_size() > 0
  end

  defp refusal(:forbidden), do: "You are not allowed to open that note."
  defp refusal(:not_found), do: "That note no longer exists."

  defp error_text(:forbidden), do: "You are not allowed to export notes."
  defp error_text(message) when is_binary(message), do: message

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

  defp query(q, page) do
    Enum.filter([q != "" && {"q", q}, page > 1 && {"page", page}], & &1)
  end

  defp list_path(q, page) do
    case query(q, page) do
      [] -> ~p"/"
      query -> ~p"/?#{query}"
    end
  end

  defp new_path(q, page) do
    case query(q, page) do
      [] -> ~p"/notes/new"
      query -> ~p"/notes/new?#{query}"
    end
  end

  defp note_path(id, q, page) do
    case query(q, page) do
      [] -> ~p"/notes/#{id}"
      query -> ~p"/notes/#{id}?#{query}"
    end
  end

  # The current screen with another search or page: the open note stays open.
  defp self_path("new", q, page), do: new_path(q, page)
  defp self_path(nil, q, page), do: list_path(q, page)
  defp self_path(id, q, page), do: note_path(id, q, page)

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
