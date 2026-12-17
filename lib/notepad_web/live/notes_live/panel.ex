defmodule NotepadWeb.NotesLive.Panel do
  @moduledoc """
  The side panel beside the open note (`#note-panel`), opened and closed with
  `#panel-toggle` or Ctrl/⌘-. :

    * pin and star (each user's own; they change only that user's list)
    * **Outline** – the note's headings; a click scrolls the text to one
    * **Info** – word and character counts, who created and last edited it
    * **History** – one entry per edit session: who, when, what changed; an
      entry opens a preview with the changes and a Restore button
    * **Images** – the pictures added to the note

  History and images are loaded by `NotepadWeb.NotesLive` when their tab is
  opened, into the `versions` and `assets` streams.
  """
  use NotepadWeb, :html

  alias Notepad.{LocalTime, Money}
  alias Notepad.Notes.Content
  alias NotepadWeb.NotesLive.Doc

  @tabs [
    {"outline", "Outline", "hero-bars-3-bottom-left"},
    {"info", "Info", "hero-information-circle"},
    {"history", "History", "hero-clock"},
    {"assets", "Images", "hero-photo"}
  ]

  attr :note, :any, required: true
  attr :tab, :string, required: true
  attr :open, :boolean, required: true
  attr :versions, :any, required: true, doc: "the versions stream"
  attr :assets, :any, required: true, doc: "the assets stream"

  def panel(assigns) do
    assigns = assign(assigns, :tabs, @tabs)

    ~H"""
    <aside
      id="note-panel"
      class="note-panel"
      aria-label="Note details"
      hidden={!@open}
      data-open={to_string(@open)}
    >
      <header class="panel-head">
        <p class="panel-title">Details</p>
        <div class="flex items-center gap-1">
          <button
            type="button"
            id="pin-note"
            class={["btn btn-ghost btn-sm btn-square mark-btn", @note.pinned && "is-on"]}
            aria-pressed={to_string(@note.pinned == true)}
            aria-label={if @note.pinned, do: "Unpin", else: "Pin to the top of my list"}
            title={if @note.pinned, do: "Unpin", else: "Pin to the top of my list"}
            disabled={is_nil(@note.id)}
            phx-click="toggle_pin"
          >
            <.icon
              name={if @note.pinned, do: "hero-map-pin-solid", else: "hero-map-pin"}
              class="size-4"
            />
          </button>
          <button
            type="button"
            id="star-note"
            class={["btn btn-ghost btn-sm btn-square mark-btn mark-star", @note.starred && "is-on"]}
            aria-pressed={to_string(@note.starred == true)}
            aria-label={if @note.starred, do: "Remove the star", else: "Star this note"}
            title={if @note.starred, do: "Remove the star", else: "Star this note"}
            disabled={is_nil(@note.id)}
            phx-click="toggle_star"
          >
            <.icon name={if @note.starred, do: "hero-star-solid", else: "hero-star"} class="size-4" />
          </button>
          <button
            type="button"
            class="btn btn-ghost btn-sm btn-square"
            aria-label="Close the panel"
            title="Close the panel (Ctrl+.)"
            phx-click={JS.dispatch("click", to: "#panel-toggle")}
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>
      </header>

      <nav class="panel-tabs" role="tablist" aria-label="Details">
        <button
          :for={{id, label, icon} <- @tabs}
          type="button"
          id={"panel-tab-" <> id}
          role="tab"
          class="panel-tab"
          aria-selected={to_string(@tab == id)}
          aria-controls={"panel-body-" <> id}
          phx-click="panel_tab"
          phx-value-tab={id}
        >
          <.icon name={icon} class="size-4" />
          <span>{label}</span>
        </button>
      </nav>

      <div id={"panel-body-" <> @tab} class="panel-body" role="tabpanel">
        <%= case @tab do %>
          <% "outline" -> %>
            <.outline note={@note} />
          <% "info" -> %>
            <.info note={@note} />
          <% "history" -> %>
            <.history note={@note} versions={@versions} />
          <% "assets" -> %>
            <.assets note={@note} assets={@assets} />
        <% end %>
      </div>
    </aside>
    """
  end

  attr :note, :any, required: true

  defp outline(assigns) do
    assigns = assign(assigns, :headings, Content.outline(assigns.note.content))

    ~H"""
    <%= if @headings == [] do %>
      <div class="panel-empty" id="outline-empty">
        <.icon name="hero-bars-3-bottom-left" class="size-6" />
        <p class="font-medium text-ink-2">No headings yet</p>
        <p>
          Headings you add (type
          <.kbd>/</.kbd>
          then “Heading”) are listed here.
        </p>
      </div>
    <% else %>
      <ol id="outline" class="outline">
        <li :for={h <- @headings}>
          <button
            type="button"
            class={["outline-item", "outline-h#{h.level}"]}
            data-outline-index={h.index}
          >
            {if h.text == "", do: "Untitled heading", else: h.text}
          </button>
        </li>
      </ol>
    <% end %>
    """
  end

  attr :note, :any, required: true

  defp info(assigns) do
    assigns =
      assigns
      |> assign(:stats, Content.stats(assigns.note.body || ""))
      |> assign(:editor, assigns.note.id && (assigns.note.updated_by || assigns.note.owner))

    ~H"""
    <div id="note-stats" class="panel-stats">
      <div class="panel-stat">
        <p class="panel-stat-value" id="stat-words">{group(@stats.words)}</p>
        <p class="panel-stat-label">Words</p>
      </div>
      <div class="panel-stat">
        <p class="panel-stat-value" id="stat-characters">{group(@stats.characters)}</p>
        <p class="panel-stat-label">Characters</p>
      </div>
      <div class="panel-stat">
        <p class="panel-stat-value">{group(@stats.paragraphs)}</p>
        <p class="panel-stat-label">Paragraphs</p>
      </div>
      <div class="panel-stat">
        <p class="panel-stat-value">{@stats.read_minutes} min</p>
        <p class="panel-stat-label">Read time</p>
      </div>
    </div>

    <%= if @note.id do %>
      <dl class="panel-facts">
        <div id="fact-edited">
          <dt>Last edited</dt>
          <dd>
            <.avatar :if={@editor} name={@editor.username} size="sm" />
            <span class="min-w-0">
              <span class="block truncate font-medium text-ink">
                {(@editor && @editor.username) || "—"}
              </span>
              <span class="block text-ink-3" title={LocalTime.format(@note.updated_at)}>
                {LocalTime.friendly(@note.updated_at)}
              </span>
            </span>
          </dd>
        </div>
        <div id="fact-created">
          <dt>Created</dt>
          <dd>
            <.avatar :if={@note.owner} name={@note.owner.username} size="sm" />
            <span class="min-w-0">
              <span class="block truncate font-medium text-ink">
                {@note.owner && @note.owner.username}
              </span>
              <span class="block text-ink-3" title={LocalTime.format(@note.inserted_at)}>
                {LocalTime.friendly(@note.inserted_at)}
              </span>
            </span>
          </dd>
        </div>
        <div>
          <dt>Amount</dt>
          <dd class="font-medium tabular-nums text-ink">
            {if @note.amount_paise, do: Money.format(@note.amount_paise), else: "None"}
          </dd>
        </div>
      </dl>
    <% else %>
      <p class="panel-note">The rest fills in once the note is saved: give it a title.</p>
    <% end %>
    """
  end

  attr :note, :any, required: true
  attr :versions, :any, required: true

  defp history(assigns) do
    ~H"""
    <%= if @note.id do %>
      <p class="panel-note">
        One entry each time someone edits the note. Open one to see what changed.
      </p>
      <ol id="versions" class="versions" phx-update="stream">
        <li id="versions-empty" class="hidden only:block panel-empty">
          <.icon name="hero-clock" class="size-6" />
          <p>No history yet.</p>
        </li>
        <li :for={{dom_id, v} <- @versions} id={dom_id}>
          <button
            type="button"
            class="version"
            phx-click="show_version"
            phx-value-id={v.id}
            aria-label={"Version by #{v.username}, #{v.when}"}
          >
            <.avatar name={v.username} size="sm" />
            <span class="min-w-0 flex-1">
              <span class="version-line">
                <span class="truncate font-medium text-ink">{v.username}</span>
                <.tag :if={v.open?} color="green" dot>Editing now</.tag>
                <.tag :if={!v.open? && v.current?} color="blue">Current</.tag>
              </span>
              <span class="version-what">{v.summary}</span>
              <span class="version-when" title={v.when_full}>{v.when}</span>
            </span>
          </button>
        </li>
      </ol>
    <% else %>
      <p class="panel-note">History starts once the note is saved: give it a title.</p>
    <% end %>
    """
  end

  attr :note, :any, required: true
  attr :assets, :any, required: true

  defp assets(assigns) do
    ~H"""
    <%= if @note.id do %>
      <p class="panel-note">
        Add a picture with the image button, or paste or drop one into the text. Up to 5 MB each.
      </p>
      <ul id="assets" class="asset-grid" phx-update="stream">
        <li id="assets-empty" class="hidden only:block panel-empty">
          <.icon name="hero-photo" class="size-6" />
          <p>No images in this note.</p>
        </li>
        <li :for={{dom_id, a} <- @assets} id={dom_id}>
          <button type="button" class="asset" data-asset-src={a.src} title={a.filename}>
            <img src={a.src} alt="" loading="lazy" />
            <span class="asset-name">{a.filename}</span>
            <span class="asset-meta">
              {a.size}
              <.tag :if={!a.used?} color="yellow">Not in the note</.tag>
            </span>
          </button>
        </li>
      </ul>
    <% else %>
      <p class="panel-note">Images can be added once the note is saved: give it a title.</p>
    <% end %>
    """
  end

  @doc """
  The preview of one version: its text as it was, what its edit session
  changed, and Restore.
  """
  attr :preview, :map, required: true
  attr :can_restore, :boolean, required: true

  def version_sheet(assigns) do
    ~H"""
    <.sheet id="version-panel" title={@preview.heading} on_close="close_version" wide>
      <:desc>{@preview.subtitle}</:desc>

      <section class="vp-section">
        <h3 class="vp-label">What changed</h3>
        <p :if={@preview.changes == []} class="text-[13px] text-ink-3">
          {@preview.no_change_text}
        </p>
        <dl :if={@preview.fields != []} class="vp-fields">
          <div :for={{label, old, new} <- @preview.fields}>
            <dt>{label}</dt>
            <dd>
              <del :if={old != nil}>{old}</del>
              <.icon :if={old != nil} name="hero-arrow-right-mini" class="size-4 text-ink-4" />
              <ins>{new}</ins>
            </dd>
          </div>
        </dl>
        <div :if={@preview.diff != []} id="version-diff" class="vp-diff" aria-label="Text changes">
          <p :for={{kind, line} <- @preview.diff} class={"diff-#{kind}"}>
            <span class="diff-sign" aria-hidden="true">{diff_sign(kind)}</span>
            <span>{if line == "", do: " ", else: line}</span>
          </p>
        </div>
      </section>

      <section class="vp-section">
        <h3 class="vp-label">The note in this version</h3>
        <div class="vp-doc">
          <p class="vp-title">{@preview.version.title}</p>
          <div class="rt-content rt-readonly">
            {Doc.to_html(@preview.version.content, @preview.version.body || "")}
          </div>
        </div>
      </section>

      <:footer>
        <.button phx-click="close_version" variant="ghost">Close</.button>
        <.button
          :if={@can_restore && !@preview.current?}
          id="restore-version"
          variant="primary"
          icon="hero-arrow-uturn-left"
          phx-click="restore_version"
          phx-value-id={@preview.version.id}
          phx-disable-with="Restoring…"
        >
          Restore this version
        </.button>
      </:footer>
    </.sheet>
    """
  end

  defp diff_sign(:ins), do: "+"
  defp diff_sign(:del), do: "−"
  defp diff_sign(_), do: ""

  # ── Building the rows ─────────────────────────────────────────────────

  @doc "Turns versions (newest first) into history rows."
  def version_rows(versions) do
    versions
    |> Enum.with_index()
    |> Enum.map(fn {v, i} ->
      %{
        id: v.id,
        username: v.username,
        summary: summary(v),
        open?: is_nil(v.closed_at),
        current?: i == 0,
        when: when_text(v),
        when_full: LocalTime.format(v.updated_at)
      }
    end)
  end

  defp when_text(v) do
    from = LocalTime.friendly(v.inserted_at)
    to = LocalTime.short(v.updated_at)

    if DateTime.diff(v.updated_at, v.inserted_at) < 60 or v.kind != "edit",
      do: from,
      else: from <> " – " <> to
  end

  @doc false
  def summary(%{kind: "create"}), do: "Created the note"
  def summary(%{kind: "restore"}), do: "Restored an earlier version"

  def summary(v) do
    case changes(v) do
      [] -> "No changes"
      [:format] -> "Changed the formatting"
      list -> "Changed the " <> join(Enum.map(list, &field_name/1))
    end
  end

  defp field_name(:title), do: "title"
  defp field_name(:body), do: "text"
  defp field_name(:amount), do: "amount"
  defp field_name(:format), do: "formatting"

  defp join([one]), do: one
  defp join(list), do: Enum.join(Enum.drop(list, -1), ", ") <> " and " <> List.last(list)

  # What a version's edit session changed, compared with the note before it.
  defp changes(%{base: nil}), do: [:title, :body]

  defp changes(%{base: base} = v) do
    text = [
      base["title"] != v.title && :title,
      (base["body"] || "") != (v.body || "") && :body,
      base["amount_paise"] != v.amount_paise && :amount
    ]

    found = Enum.filter(text, & &1)

    if found == [] and base["content"] != v.content, do: [:format], else: found
  end

  @doc "Builds the preview of a version for `version_sheet/1`."
  def preview(version, current?) do
    base = version.base || %{}
    changes = changes(version)
    old_body = if version.base, do: base["body"] || "", else: ""

    fields =
      [
        :title in changes &&
          {"Title", version.base && base["title"], version.title},
        :amount in changes &&
          {"Amount", money(base["amount_paise"]), money(version.amount_paise)}
      ]
      |> Enum.filter(& &1)

    %{
      version: version,
      current?: current?,
      heading: summary(version),
      subtitle: "By #{version.username} · #{LocalTime.format(version.updated_at)}",
      changes: changes,
      fields: fields,
      diff: if(:body in changes, do: line_diff(old_body, version.body || ""), else: []),
      no_change_text:
        if(changes == [:format],
          do: "Only the formatting changed; the words are the same.",
          else: "Nothing changed in this version."
        )
    }
    |> then(fn p -> if changes == [:format], do: %{p | changes: []}, else: p end)
  end

  defp money(nil), do: "None"
  defp money(paise), do: Money.format(paise)

  @max_diff_lines 400

  @doc """
  The lines added and removed between two texts, with a line of context
  around each change; long unchanged stretches become `…`.

      iex> NotepadWeb.NotesLive.Panel.line_diff("a\\nb", "a\\nc")
      [{:eq, "a"}, {:del, "b"}, {:ins, "c"}]
  """
  def line_diff(old, new) do
    old
    |> String.split("\n")
    |> Enum.take(5000)
    |> List.myers_difference(new |> String.split("\n") |> Enum.take(5000))
    |> Enum.flat_map(fn
      {:eq, lines} -> context(lines)
      {kind, lines} -> Enum.map(lines, &{kind, &1})
    end)
    |> trim_context()
    |> Enum.take(@max_diff_lines)
  end

  defp context(lines) when length(lines) <= 3, do: Enum.map(lines, &{:eq, &1})

  defp context(lines) do
    [{:eq, hd(lines)}, {:gap, "…"}, {:eq, List.last(lines)}]
  end

  # No gap mark at the very start or end of the diff.
  defp trim_context(diff) do
    diff
    |> drop_leading_gap()
    |> Enum.reverse()
    |> drop_leading_gap()
    |> Enum.reverse()
  end

  defp drop_leading_gap([{:eq, _}, {:gap, _} | rest]), do: rest
  defp drop_leading_gap(diff), do: diff

  @doc "Turns assets into image rows; `used` holds the ids found in the note's text."
  def asset_rows(assets, used) do
    Enum.map(assets, fn a ->
      %{
        id: a.id,
        filename: a.filename,
        src: "/notes/#{a.note_id}/assets/#{a.id}",
        size: size_text(a.byte_size),
        used?: MapSet.member?(used, a.id)
      }
    end)
  end

  defp size_text(bytes) when bytes < 1024, do: "#{bytes} B"
  defp size_text(bytes) when bytes < 1_048_576, do: "#{Float.round(bytes / 1024, 1)} KB"
  defp size_text(bytes), do: "#{Float.round(bytes / 1_048_576, 1)} MB"

  defp group(n), do: n |> Integer.to_string() |> NotepadWeb.NotesLive.Editor.group()
end
