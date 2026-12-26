defmodule NotepadWeb.NotesLive.Editor do
  @moduledoc """
  The open note (FR-06): a bar with the save status, a formatting toolbar, a
  large title with a character counter and the note's rich text.

  The text box, the toolbar and the title are run in the browser by the
  `RichEditor` hook (`assets/js/editor/hook.js`), which saves on its own a
  moment after typing stops: there is no Save button. Those parts are drawn
  here once per opened note and then left alone by LiveView
  (`phx-update="ignore"`); `editor_key` changes when the note must be drawn
  afresh (another note, a reload after a conflict, a restored version).

  The note's text is drawn as escaped HTML by `NotepadWeb.NotesLive.Doc`.
  """
  use NotepadWeb, :html

  alias Notepad.LocalTime
  alias NotepadWeb.NotesLive.Doc

  @text_colors [
    {"Default", nil},
    {"Grey", "#6b7280"},
    {"Red", "#dc2626"},
    {"Orange", "#ea580c"},
    {"Amber", "#ca8a04"},
    {"Green", "#16a34a"},
    {"Teal", "#0d9488"},
    {"Blue", "#2563eb"},
    {"Purple", "#7c3aed"},
    {"Pink", "#db2777"}
  ]

  @highlights [
    {"None", nil},
    {"Yellow", "#fef08a"},
    {"Green", "#bbf7d0"},
    {"Blue", "#bfdbfe"},
    {"Purple", "#e9d5ff"},
    {"Pink", "#fbcfe8"},
    {"Orange", "#fed7aa"},
    {"Grey", "#e5e7eb"}
  ]

  attr :note, :any, required: true
  attr :editor_key, :string, required: true
  attr :close_path, :string, required: true
  attr :confirm_delete, :boolean, required: true
  attr :conflict, :any, default: nil
  attr :title_error, :string, default: nil
  attr :panel_open, :boolean, required: true
  attr :uploads, :map, required: true
  attr :can_delete, :boolean, default: false
  attr :key_holder_id, :integer, default: nil, doc: "the Admin with the verified tick"

  def pane(assigns) do
    ~H"""
    <header class="editor-bar">
      <.button
        id="close-editor"
        variant="ghost"
        size="sm"
        square
        icon="hero-x-mark"
        aria-label="Close the note"
        title="Close (Esc)"
        patch={@close_path}
      />
      <div
        id="save-status"
        class="save-status"
        phx-update="ignore"
        data-state="saved"
        role="status"
        aria-live="polite"
      >
        <span class="save-status-icon" aria-hidden="true">
          <.icon name="hero-check-circle-mini" class="save-icon-saved size-3.5" />
          <.icon name="hero-arrow-path-mini" class="save-icon-saving size-3.5" />
          <.icon name="hero-signal-slash-mini" class="save-icon-offline size-3.5" />
          <.icon name="hero-exclamation-triangle-mini" class="save-icon-warn size-3.5" />
          <.icon name="hero-information-circle-mini" class="save-icon-info size-3.5" />
        </span>
        <span data-status-text></span>
      </div>

      <div class="ml-auto flex items-center gap-1">
        <.button
          :if={@note.id}
          id="export-note"
          variant="ghost"
          size="sm"
          square
          icon="hero-arrow-down-tray"
          aria-label="Export note"
          title="Export this note (PDF, Word, Excel, CSV)"
          phx-click="export_note"
        />
        <.button
          :if={@note.id && @can_delete}
          id="delete-note"
          variant="danger-ghost"
          size="sm"
          square
          icon="hero-trash"
          aria-label="Delete note"
          title="Delete note"
          phx-click="ask_delete"
        />
        <button
          type="button"
          id="panel-toggle"
          class={["btn btn-ghost btn-sm btn-icon panel-toggle", @panel_open && "is-on"]}
          aria-controls="note-panel"
          aria-expanded={to_string(@panel_open)}
          aria-label={if @panel_open, do: "Hide the side panel", else: "Show the side panel"}
          title={if @panel_open, do: "Hide panel (Ctrl+.)", else: "Show panel (Ctrl+.)"}
          phx-click={JS.dispatch("notepad:toggle-panel") |> JS.push("toggle_panel")}
        >
          <.icon
            name={if @panel_open, do: "hero-chevron-double-right", else: "hero-chevron-double-left"}
            class="size-4"
          />
        </button>
      </div>
    </header>

    <div :if={@conflict} id="conflict-banner" class="conflict-banner" role="alert">
      <.icon name="hero-exclamation-triangle" class="size-5 shrink-0" />
      <div class="min-w-0 flex-1">
        <p class="font-semibold">{@conflict} changed this note while you were editing.</p>
        <p class="text-ink-3">
          Your latest changes are not saved. Load their version, or keep yours and save over it.
        </p>
      </div>
      <div class="flex shrink-0 gap-2">
        <.button id="load-theirs" size="sm" phx-click="load_theirs">Load their version</.button>
        <.button id="keep-mine" size="sm" variant="primary" phx-click="keep_mine">
          Keep mine
        </.button>
      </div>
    </div>

    <div id="note-editor" class="note-editor">
      <div
        id={"rt-" <> @editor_key}
        class="rt"
        phx-hook="RichEditor"
        data-rt-root
        data-key={@editor_key}
        data-note-id={@note.id}
        data-saved-label={saved_label(@note)}
        data-focus={if @note.id, do: "none", else: "title"}
      >
        <.toolbar editor_key={@editor_key} />

        <div class="editor-scroll">
          <div class="editor-inner">
            <form id="note-form" class="note-head" autocomplete="off" phx-submit="noop">
              <p :if={@note.duplicate_of_id} id="duplicate-label" class="duplicate-label">
                <.icon name="hero-document-duplicate-mini" class="size-3.5 shrink-0" />
                <span class="truncate">
                  <%= if @note.duplicate_of_title do %>
                    Duplicate of “{@note.duplicate_of_title}”
                  <% else %>
                    Duplicate
                  <% end %>
                </span>
              </p>
              <%!-- phx-patch-focused: LiveView leaves the field with the cursor as it is,
              so another note opened from the title would show this note's title. --%>
              <div id={"title-wrap-" <> @editor_key} class="title-wrap" phx-update="ignore">
                <textarea
                  id="note_title"
                  phx-patch-focused
                  name="note[title]"
                  class="editor-title"
                  rows="1"
                  maxlength="200"
                  placeholder={if(@note.id, do: @note.title, else: "Untitled note")}
                  aria-label="Title"
                  aria-describedby="title-error"
                  spellcheck="true"
                  phx-no-format
                >{@note.title}</textarea>
                <span class="title-count" data-title-count aria-hidden="true">
                  {String.length(@note.title || "")} / 200
                </span>
              </div>
              <p :if={@title_error} id="title-error" class="field-error">
                <.icon name="hero-exclamation-circle-mini" class="size-4" /> {@title_error}
              </p>

              <div class="editor-meta">
                <span :if={@note.id} class="meta-item">
                  <.avatar user={@note.owner} size="sm" />
                  <span class="truncate">{display_name(@note.owner)}</span>
                  <Layouts.verified_tick
                    :if={Layouts.verified?(@note.owner, @key_holder_id)}
                    id="note-owner-verified"
                  />
                </span>
                <span :if={@note.id} class="meta-item">
                  <span
                    class="meta-item"
                    title={"Last changed " <> LocalTime.format(@note.updated_at)}
                  >
                    <.icon name="hero-clock-mini" class="size-3.5" />
                    <span class="truncate">
                      Edited {LocalTime.short(@note.updated_at)}
                      <span :if={edited_by_other?(@note)}>by {editor_name(@note)}</span>
                    </span>
                  </span>
                  <Layouts.verified_tick
                    :if={
                      edited_by_other?(@note) and Layouts.verified?(@note.updated_by, @key_holder_id)
                    }
                    id="note-editor-verified"
                  />
                </span>
                <span :if={!@note.id} class="meta-item text-ink-4">
                  New note · saved as you type, or drag a note here to duplicate it
                </span>
              </div>
            </form>

            <div
              id={"rt-content-" <> @editor_key}
              class="rt-content"
              contenteditable="true"
              phx-update="ignore"
              role="textbox"
              aria-multiline="true"
              aria-label="Note text"
              spellcheck="true"
              data-rt-content
            >{Doc.to_html(@note.content, @note.body || "")}</div>
          </div>
        </div>

        <div
          id={"rt-slash-" <> @editor_key}
          class="rt-slash"
          role="listbox"
          aria-label="Insert"
          phx-update="ignore"
          data-rt-slash
          hidden
        >
        </div>
      </div>
    </div>

    <form id="image-upload-form" class="hidden" phx-change="upload_change" phx-submit="noop">
      <.live_file_input upload={@uploads.image} />
    </form>

    <.dialog
      :if={@confirm_delete}
      id="delete-dialog"
      title="Delete this note?"
      on_close="cancel_delete"
    >
      <strong class="font-semibold text-ink">“{@note.title}”</strong>
      will be deleted with its history and images. It can only be brought back from a backup.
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
    """
  end

  defp saved_label(%{id: nil}), do: "Not saved yet"
  defp saved_label(note), do: "Saved · " <> LocalTime.short(note.updated_at)

  defp edited_by_other?(note), do: editor_name(note) != note.owner.username

  defp editor_name(%{updated_by: %{username: name}}), do: name
  defp editor_name(%{owner: %{username: name}}), do: name
  defp editor_name(_), do: ""

  attr :editor_key, :string, required: true

  defp toolbar(assigns) do
    assigns =
      assigns
      |> assign(:text_colors, @text_colors)
      |> assign(:highlights, @highlights)

    # No phx-update="ignore": LiveView already leaves an unchanged toolbar
    # (and the hook's pressed states) alone, and inside a newly added ignored
    # element it drew the buttons empty after switching notes.
    ~H"""
    <div
      id={"rt-toolbar-" <> @editor_key}
      class="rt-toolbar"
      role="toolbar"
      aria-label="Formatting"
      data-rt-toolbar
    >
      <%!-- The rt-hide-N parts leave the bar for the More menu at its end
           as the editor narrows; N is the stage (editor.css, .rt-toolbar). --%>
      <div class="rt-group rt-hide-4">
        <.tool cmd="undo" icon="hero-arrow-uturn-left" label="Undo" keys="Ctrl+Z" />
        <.tool cmd="redo" icon="hero-arrow-uturn-right" label="Redo" keys="Ctrl+Y" />
      </div>

      <div class="rt-group">
        <div class="rt-menu-wrap">
          <button
            type="button"
            class="rt-btn rt-btn-wide"
            data-menu="block"
            aria-haspopup="true"
            aria-expanded="false"
            title="Text style"
          >
            <span data-block-label class="rt-btn-label">Normal text</span>
            <.icon name="hero-chevron-down-mini" class="size-3.5 opacity-60" />
          </button>
          <div class="rt-menu rt-menu-blocks" role="menu" data-rt-menu hidden>
            <.menu_item cmd="block" value="p" keys="Ctrl+Alt+0">
              <span class="rt-prev-p">Normal text</span>
            </.menu_item>
            <.menu_item cmd="block" value="h1" keys="Ctrl+Alt+1">
              <span class="rt-prev-h1">Heading 1</span>
            </.menu_item>
            <.menu_item cmd="block" value="h2" keys="Ctrl+Alt+2">
              <span class="rt-prev-h2">Heading 2</span>
            </.menu_item>
            <.menu_item cmd="block" value="h3" keys="Ctrl+Alt+3">
              <span class="rt-prev-h3">Heading 3</span>
            </.menu_item>
            <.menu_item cmd="block" value="blockquote">
              <span class="rt-prev-quote">Quote</span>
            </.menu_item>
            <.menu_item cmd="block" value="pre">
              <span class="rt-prev-code">Code block</span>
            </.menu_item>
          </div>
        </div>

        <div class="rt-menu-wrap rt-hide-4">
          <button
            type="button"
            class="rt-btn rt-btn-wide"
            data-menu="font"
            aria-haspopup="true"
            aria-expanded="false"
            title="Font"
          >
            <span data-font-label class="rt-btn-label">Noto Sans</span>
            <.icon name="hero-chevron-down-mini" class="size-3.5 opacity-60" />
          </button>
          <div class="rt-menu" role="menu" data-rt-menu hidden>
            <.menu_item :for={{key, label, css} <- Doc.font_options()} cmd="font" value={key}>
              <span style={"font-family: " <> css}>{label}</span>
            </.menu_item>
          </div>
        </div>

        <div class="rt-menu-wrap rt-hide-5">
          <button
            type="button"
            class="rt-btn"
            data-menu="color"
            aria-haspopup="true"
            aria-expanded="false"
            aria-label="Text colour and highlight"
            title="Colour"
          >
            <span class="rt-color-icon" aria-hidden="true">
              A<span class="rt-color-bar" data-color-bar></span>
            </span>
            <.icon name="hero-chevron-down-mini" class="size-3.5 opacity-60" />
          </button>
          <div class="rt-menu rt-menu-colors" role="menu" data-rt-menu hidden>
            <.colour_choices text_colors={@text_colors} highlights={@highlights} />
          </div>
        </div>
      </div>

      <div class="rt-group">
        <.tool cmd="bold" icon="hero-bold" label="Bold" keys="Ctrl+B" />
        <.tool cmd="italic" icon="hero-italic" label="Italic" keys="Ctrl+I" />
        <.tool cmd="underline" icon="hero-underline" label="Underline" keys="Ctrl+U" />
        <.tool
          cmd="strikeThrough"
          icon="hero-strikethrough"
          label="Strikethrough"
          keys="Ctrl+Shift+X"
          class="rt-hide-3"
        />
        <.tool
          cmd="code"
          icon="hero-code-bracket"
          label="Inline code"
          keys="Ctrl+E"
          class="rt-hide-3"
        />
      </div>

      <div class="rt-group">
        <div class="rt-menu-wrap">
          <button
            type="button"
            class="rt-btn rt-align-btn"
            data-menu="align"
            data-align="left"
            aria-haspopup="true"
            aria-expanded="false"
            aria-label="Alignment"
            title="Alignment"
          >
            <.icon name="hero-bars-3-bottom-left" class="size-4 rt-align-left" />
            <.icon name="hero-bars-3" class="size-4 rt-align-center" />
            <.icon name="hero-bars-3-bottom-right" class="size-4 rt-align-right" />
            <.icon name="hero-bars-4" class="size-4 rt-align-justify" />
            <.icon name="hero-chevron-down-mini" class="size-3.5 opacity-60" />
          </button>
          <div class="rt-menu" role="menu" data-rt-menu hidden>
            <.menu_item cmd="align" value="left" icon="hero-bars-3-bottom-left">Left</.menu_item>
            <.menu_item cmd="align" value="center" icon="hero-bars-3">Centre</.menu_item>
            <.menu_item cmd="align" value="right" icon="hero-bars-3-bottom-right">Right</.menu_item>
            <.menu_item cmd="align" value="justify" icon="hero-bars-4">Justify</.menu_item>
          </div>
        </div>
        <.tool cmd="ul" icon="hero-list-bullet" label="Bulleted list" keys="Ctrl+Shift+8" />
        <.tool cmd="ol" icon="hero-numbered-list" label="Numbered list" keys="Ctrl+Shift+7" />
        <.tool
          cmd="task"
          icon="hero-check-circle"
          label="Checklist"
          keys="Ctrl+Shift+9"
          class="rt-hide-3"
        />
        <.tool
          cmd="outdent"
          icon="hero-chevron-double-left"
          label="Decrease indent"
          keys="Shift+Tab"
          class="rt-hide-3"
        />
        <.tool
          cmd="indent"
          icon="hero-chevron-double-right"
          label="Increase indent"
          keys="Tab"
          class="rt-hide-3"
        />
      </div>

      <div class="rt-group rt-hide-2">
        <div class="rt-menu-wrap">
          <button
            type="button"
            class="rt-btn"
            data-menu="table"
            aria-haspopup="true"
            aria-expanded="false"
            aria-label="Table"
            title="Table"
          >
            <.icon name="hero-table-cells" class="size-4" />
            <.icon name="hero-chevron-down-mini" class="size-3.5 opacity-60" />
          </button>
          <div class="rt-menu" role="menu" data-rt-menu hidden>
            <.menu_item cmd="table" icon="hero-table-cells">Insert table</.menu_item>
            <div class="rt-menu-sep" role="separator"></div>
            <.menu_item cmd="rowAbove" table_op>Row above</.menu_item>
            <.menu_item cmd="rowBelow" table_op>Row below</.menu_item>
            <.menu_item cmd="colLeft" table_op>Column left</.menu_item>
            <.menu_item cmd="colRight" table_op>Column right</.menu_item>
            <div class="rt-menu-sep" role="separator"></div>
            <.menu_item cmd="deleteRow" table_op danger>Delete row</.menu_item>
            <.menu_item cmd="deleteCol" table_op danger>Delete column</.menu_item>
            <.menu_item cmd="deleteTable" table_op danger>Delete table</.menu_item>
          </div>
        </div>
        <.tool cmd="image" icon="hero-photo" label="Image" />
        <.tool cmd="hr" icon="hero-minus" label="Divider" />
      </div>

      <div class="rt-group rt-hide-2">
        <.tool cmd="clear" icon="hero-backspace" label="Clear formatting" />
      </div>

      <div class="rt-group rt-more">
        <div class="rt-menu-wrap">
          <button
            type="button"
            class="rt-btn"
            data-menu="more"
            aria-haspopup="true"
            aria-expanded="false"
            aria-label="More"
            title="More"
          >
            <.icon name="hero-ellipsis-horizontal" class="size-4" />
          </button>
          <%!-- Each section shows while its buttons are off the bar. --%>
          <div class="rt-menu rt-menu-more" role="menu" data-rt-menu hidden>
            <div class="rt-more-part rt-more-4">
              <.menu_item cmd="undo" icon="hero-arrow-uturn-left" keys="Ctrl+Z">Undo</.menu_item>
              <.menu_item cmd="redo" icon="hero-arrow-uturn-right" keys="Ctrl+Y">Redo</.menu_item>
              <p class="rt-menu-title">Font</p>
              <.menu_item :for={{key, label, css} <- Doc.font_options()} cmd="font" value={key}>
                <span style={"font-family: " <> css}>{label}</span>
              </.menu_item>
            </div>
            <div class="rt-more-part rt-more-5">
              <.colour_choices text_colors={@text_colors} highlights={@highlights} />
            </div>
            <div class="rt-more-part rt-more-3">
              <.menu_item cmd="strikeThrough" icon="hero-strikethrough" keys="Ctrl+Shift+X">
                Strikethrough
              </.menu_item>
              <.menu_item cmd="code" icon="hero-code-bracket" keys="Ctrl+E">Inline code</.menu_item>
              <.menu_item cmd="task" icon="hero-check-circle" keys="Ctrl+Shift+9">
                Checklist
              </.menu_item>
              <.menu_item cmd="outdent" icon="hero-chevron-double-left" keys="Shift+Tab">
                Decrease indent
              </.menu_item>
              <.menu_item cmd="indent" icon="hero-chevron-double-right" keys="Tab">
                Increase indent
              </.menu_item>
            </div>
            <div class="rt-more-part">
              <.menu_item cmd="table" icon="hero-table-cells">Insert table</.menu_item>
              <.menu_item cmd="rowAbove" table_op>Row above</.menu_item>
              <.menu_item cmd="rowBelow" table_op>Row below</.menu_item>
              <.menu_item cmd="colLeft" table_op>Column left</.menu_item>
              <.menu_item cmd="colRight" table_op>Column right</.menu_item>
              <.menu_item cmd="deleteRow" table_op danger>Delete row</.menu_item>
              <.menu_item cmd="deleteCol" table_op danger>Delete column</.menu_item>
              <.menu_item cmd="deleteTable" table_op danger>Delete table</.menu_item>
              <div class="rt-menu-sep" role="separator"></div>
              <.menu_item cmd="image" icon="hero-photo">Image</.menu_item>
              <.menu_item cmd="hr" icon="hero-minus">Divider</.menu_item>
              <.menu_item cmd="clear" icon="hero-backspace">Clear formatting</.menu_item>
            </div>
          </div>
        </div>
      </div>
    </div>
    """
  end

  attr :text_colors, :list, required: true
  attr :highlights, :list, required: true

  # The text colour and highlight swatches, in the colour menu and in More.
  defp colour_choices(assigns) do
    ~H"""
    <p class="rt-menu-title">Text colour</p>
    <div class="rt-swatches">
      <button
        :for={{name, hex} <- @text_colors}
        type="button"
        role="menuitem"
        class={["rt-swatch", !hex && "rt-swatch-none"]}
        style={hex && "--swatch: #{hex}"}
        data-cmd="color"
        data-value={hex || ""}
        title={name}
        aria-label={"Text colour: " <> name}
      >
        A
      </button>
    </div>
    <p class="rt-menu-title">Highlight</p>
    <div class="rt-swatches">
      <button
        :for={{name, hex} <- @highlights}
        type="button"
        role="menuitem"
        class={["rt-swatch rt-swatch-fill", !hex && "rt-swatch-none"]}
        style={hex && "--swatch: #{hex}"}
        data-cmd="highlight"
        data-value={hex || ""}
        title={name}
        aria-label={"Highlight: " <> name}
      >
        <.icon :if={!hex} name="hero-no-symbol-mini" class="size-3.5" />
      </button>
    </div>
    """
  end

  attr :cmd, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true
  attr :keys, :string, default: nil
  attr :class, :string, default: nil

  defp tool(assigns) do
    ~H"""
    <button
      type="button"
      class={["rt-btn", @class]}
      data-cmd={@cmd}
      aria-label={@label}
      aria-pressed={pressable?(@cmd) && "false"}
      title={if @keys, do: "#{@label} (#{@keys})", else: @label}
    >
      <.icon name={@icon} class="size-4" />
    </button>
    """
  end

  defp pressable?(cmd), do: cmd in ~w(bold italic underline strikeThrough code ul ol task)

  attr :cmd, :string, required: true
  attr :value, :string, default: nil
  attr :icon, :string, default: nil
  attr :keys, :string, default: nil
  attr :table_op, :boolean, default: false
  attr :danger, :boolean, default: false
  slot :inner_block, required: true

  defp menu_item(assigns) do
    ~H"""
    <button
      type="button"
      role="menuitemradio"
      class={["rt-menu-item", @danger && "rt-menu-danger"]}
      data-cmd={@cmd}
      data-value={@value}
      data-table-op={@table_op && "true"}
      aria-pressed="false"
    >
      <.icon :if={@icon} name={@icon} class="size-4 text-ink-3" />
      <span class="flex-1">{render_slot(@inner_block)}</span>
      <span :if={@keys} class="rt-menu-keys">{@keys}</span>
      <.icon name="hero-check-mini" class="rt-menu-check size-4" />
    </button>
    """
  end

  @doc "The empty editor pane, shown on wide windows when no note is open."
  def empty(assigns) do
    ~H"""
    <div id="editor-empty-wrap" class="editor-empty">
      <.empty_state id="editor-empty" icon="hero-pencil-square" title="No note open">
        Pick a note from the list, or start a new one.
      </.empty_state>
      <p class="editor-empty-keys">
        <.kbd>Ctrl</.kbd>
        <.kbd>N</.kbd>
        new note ·
        <.kbd>Ctrl</.kbd>
        <.kbd>K</.kbd>
        search
      </p>
    </div>
    """
  end

  @doc """
  The dialog the editor opens when a note can't be saved before the user
  leaves it or closes the window (someone else changed it, for example). The
  hook fills in the reason, and "Leave" or "Close".
  """
  def unsaved_dialog(assigns) do
    ~H"""
    <div id="unsaved-dialog" class="dialog-wrap" phx-update="ignore" hidden>
      <div
        class="dialog"
        role="alertdialog"
        aria-modal="true"
        aria-labelledby="unsaved-title"
        aria-describedby="unsaved-reason"
      >
        <div class="dialog-body">
          <div class="dialog-icon dialog-icon-warn">
            <.icon name="hero-exclamation-triangle" />
          </div>
          <div class="min-w-0 flex-1">
            <h2 id="unsaved-title" class="dialog-title">Leave without saving?</h2>
            <p id="unsaved-reason" class="dialog-text" data-reason></p>
          </div>
        </div>
        <div class="dialog-foot">
          <button type="button" id="unsaved-discard" class="btn btn-danger-ghost">
            Leave without saving
          </button>
          <button type="button" id="unsaved-keep" class="btn btn-primary">Keep editing</button>
        </div>
      </div>
    </div>
    """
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
