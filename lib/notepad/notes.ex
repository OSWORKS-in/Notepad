defmodule Notepad.Notes do
  @moduledoc """
  Notes (FR-06 to FR-12).

  Every function takes the signed-in user (`actor`) and checks
  `Notepad.Authz` itself, so a forged request for someone else's note is
  refused here, not just hidden on screen (FR-07, FR-08). A refused attempt
  is written to the activity log.

  Every change is saved in one transaction together with its activity log
  entry (FR-12): both are saved or neither is. That includes each autosave.

  ## Autosave and edit sessions

  The editor saves as the user types (`autosave/4`). Each save writes a
  `note_update` entry with the old and new values of what that save changed,
  in the same transaction as the note. The saves one user makes to one note
  between opening it and leaving it form an *edit session*: an open
  `Notepad.Notes.Version` row that autosave keeps up to date, and whose id
  each entry carries as `session_id`, so the activity screen can show a
  session as one row. When the session ends (`close_edits/2`, or
  `close_idle_edits/1` after two minutes without typing, or at the next start
  after a crash) the row is closed and becomes part of the note's version
  history.

  Pins, stars (`toggle_pin/2`, `toggle_star/2`) and the order a user gives the
  list by hand (`move_note/4`) are each user's own and are not logged. Images
  (`add_asset/3`) are kept in the database.
  """

  import Ecto.Query
  require Logger
  alias Ecto.Multi
  alias Notepad.{Audit, Authz, Paging, Repo}
  alias Notepad.Audit.Change
  alias Notepad.Notes.{Asset, Mark, Note, Pictures, Version}

  @per_page 50
  @logged_fields [:title, :body, :amount_paise]
  @idle_seconds 120
  @asset_max_bytes 5 * 1024 * 1024

  @type list_result :: %{
          entries: [Note.t()],
          page: pos_integer(),
          per_page: pos_integer(),
          total_count: non_neg_integer(),
          total_pages: pos_integer(),
          page_total_paise: integer(),
          total_paise: integer()
        }

  @doc """
  Lists notes, newest first (FR-09). An Admin sees every note; a User sees
  only their own. `params` may hold `"q"` (search text, FR-10), `"page"` and
  `"sort"`: `"pinned"` puts the notes the actor pinned on top, then the ones
  they starred, then the rest, each group newest first; `"mine"` is the
  actor's own order (`move_note/4`). Any other value, or none, is plain newest
  first.

  Returns the page of notes, the total of the amounts on this page and the
  total of the amounts of all matching notes.
  """
  @spec list_notes(Notepad.Accounts.User.t(), map(), keyword()) ::
          {:ok, list_result()} | {:error, :forbidden}
  def list_notes(actor, params \\ %{}, opts \\ []) do
    with :ok <- Authz.authorize(actor, :list_notes) do
      filtered = actor |> visible_to() |> search(params["q"])

      ordered =
        from n in filtered,
          join: o in assoc(n, :owner),
          left_join: m in Mark,
          on: m.note_id == n.id and m.user_id == ^actor.id,
          order_by: ^order(params["sort"]),
          select_merge: %{
            pinned: type(fragment("? IS NOT NULL", m.pinned_at), :boolean),
            starred: type(fragment("? IS NOT NULL", m.starred_at), :boolean)
          },
          preload: [owner: o]

      page =
        Paging.paginate(
          ordered,
          filtered,
          params["page"],
          Keyword.get(opts, :per_page, @per_page)
        )

      total =
        Repo.one(from n in filtered, select: type(coalesce(sum(n.amount_paise), 0), :integer))

      page_total = page.entries |> Enum.map(&(&1.amount_paise || 0)) |> Enum.sum()

      {:ok, Map.merge(page, %{page_total_paise: page_total, total_paise: total})}
    end
  end

  # The list's order, on the bindings [note, owner, mark] of list_notes/3.
  defp order("pinned") do
    [
      asc: dynamic([_n, _o, m], is_nil(m.pinned_at)),
      desc: dynamic([_n, _o, m], m.pinned_at),
      asc: dynamic([_n, _o, m], is_nil(m.starred_at))
    ] ++ order(nil)
  end

  # A note the user's order does not hold yet is a new one: it goes on top.
  defp order("mine") do
    [
      desc: dynamic([_n, _o, m], is_nil(m.position)),
      desc: dynamic([_n, _o, m], m.position),
      desc: dynamic([n], n.inserted_at),
      desc: dynamic([n], n.id)
    ]
  end

  defp order(_), do: [desc: dynamic([n], n.updated_at), desc: dynamic([n], n.id)]

  @doc "How many notes each user owns, as `%{owner_id => count}`. Admins only."
  @spec count_by_owner(Notepad.Accounts.User.t()) :: {:ok, map()} | {:error, :forbidden}
  def count_by_owner(actor) do
    with :ok <- Authz.authorize(actor, :manage_users) do
      {:ok,
       from(n in Note, group_by: n.owner_id, select: {n.owner_id, count(n.id)})
       |> Repo.all()
       |> Map.new()}
    end
  end

  @doc "How many notes `actor` owns."
  @spec count_own(Notepad.Accounts.User.t()) :: non_neg_integer()
  def count_own(%{id: id}), do: Repo.aggregate(from(n in Note, where: n.owner_id == ^id), :count)

  @doc false
  # The notes `actor` may see. Also used by the export.
  def visible_to(actor) do
    if Authz.can?(actor, :list_all_notes, nil) do
      from(n in Note)
    else
      from(n in Note, where: n.owner_id == ^actor.id)
    end
  end

  # Case-insensitive search of title and body. Both sides are in lower case
  # already (`Note.search_text/2`), and LIKE with an explicit ESCAPE works the
  # same on SQLite and PostgreSQL.
  defp search(query, q) when is_binary(q) do
    case String.trim(q) do
      "" ->
        query

      text ->
        pattern = "%" <> (text |> Note.searchable() |> escape_like()) <> "%"
        where(query, [n], fragment("? LIKE ? ESCAPE '\\'", n.search_text, ^pattern))
    end
  end

  defp search(query, _), do: query

  defp escape_like(text), do: String.replace(text, ~r/([\\%_])/, "\\\\\\1")

  @doc "Loads a note the actor may view, with the actor's own pin and star."
  @spec get_note(Notepad.Accounts.User.t(), term()) ::
          {:ok, Note.t()} | {:error, :not_found | :forbidden}
  def get_note(actor, id) do
    with {:ok, note} <- fetch(id),
         :ok <- authorize_logged(actor, :view_note, note) do
      {:ok,
       note |> Repo.preload([:owner, :updated_by]) |> with_marks(actor) |> with_original(actor)}
    end
  end

  # The title of the note a duplicate was made from, if the actor may see it.
  defp with_original(%{duplicate_of_id: nil} = note, _actor), do: note

  defp with_original(%{duplicate_of_id: id} = note, actor) do
    title = Repo.one(from n in visible_to(actor), where: n.id == ^id, select: n.title)
    %{note | duplicate_of_title: title}
  end

  defp with_marks(note, actor) do
    case Repo.get_by(Mark, user_id: actor.id, note_id: note.id) do
      nil -> %{note | pinned: false, starred: false}
      mark -> %{note | pinned: mark.pinned_at != nil, starred: mark.starred_at != nil}
    end
  end

  @doc "Returns a changeset for the note form."
  @spec change_note(Note.t(), map()) :: Ecto.Changeset.t()
  def change_note(%Note{} = note, attrs \\ %{}) do
    note = %{note | amount: note.amount || Notepad.Money.to_input(note.amount_paise)}
    Note.changeset(note, attrs)
  end

  @doc "Creates a note owned by the actor."
  @spec create_note(Notepad.Accounts.User.t(), map()) ::
          {:ok, Note.t()}
          | {:error, :forbidden | {:not_saved, atom()}}
          | {:error, Ecto.Changeset.t()}
  def create_note(actor, attrs) do
    with :ok <- Authz.authorize(actor, :create_note) do
      changeset = %Note{owner_id: actor.id, updated_by_id: actor.id} |> Note.changeset(attrs)

      Multi.new()
      |> Multi.insert(:note, changeset)
      |> Multi.insert(:version, fn %{note: note} ->
        closed_version(actor, note, "create", nil)
      end)
      |> Audit.log_multi(:log, actor, "note_create", fn %{note: note} ->
        [note_id: note.id, details: %{"new" => snapshot(note)}]
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{note: note}} -> {:ok, note}
        {:error, :note, changeset, _} -> {:error, changeset}
        {:error, step, reason, _} -> not_saved("create", nil, step, reason)
      end
    end
  end

  @doc """
  Creates a note from an imported file, with its pictures, as one change.
  `attrs` holds the note's `"title"`, `"amount"` and `"content"`, whose
  pictures point at `import:<key>`; `images` are `%{key, filename, data}`.
  A picture that is not a PNG, JPEG, GIF or WebP image up to 5 MB is left
  out. Pictures that do not fit (`Notepad.Notes.Pictures`) stop the import,
  with a message. `file` is the imported file's name and `format` its kind, for
  the log.
  """
  @spec import_note(Notepad.Accounts.User.t(), map(), [map()], %{
          file: String.t(),
          format: String.t()
        }) ::
          {:ok, Note.t()}
          | {:error, :forbidden | String.t() | {:not_saved, atom()}}
          | {:error, Ecto.Changeset.t()}
  def import_note(actor, attrs, images, %{file: file, format: format}) do
    with :ok <- Authz.authorize(actor, :create_note) do
      insert_with_pictures(actor, %Note{}, attrs, images, "note_import", %{
        "file" => file |> Path.basename() |> String.slice(0, 255),
        "format" => format
      })
    end
  end

  @doc """
  Makes a new note of the actor's own from one they may view: the same title,
  text, amount and pictures. The pictures are copied, so neither note depends
  on the other. The new note remembers what it is a duplicate of.
  """
  @spec duplicate_note(Notepad.Accounts.User.t(), term()) ::
          {:ok, Note.t()}
          | {:error, :not_found | :forbidden | String.t() | {:not_saved, atom()}}
          | {:error, Ecto.Changeset.t()}
  def duplicate_note(actor, id) do
    with {:ok, original} <- fetch(id),
         :ok <- authorize_logged(actor, :view_note, original),
         :ok <- Authz.authorize(actor, :create_note) do
      note = %Note{amount_paise: original.amount_paise, duplicate_of_id: original.id}
      {content, asset_ids} = unlink_pictures(original.content, original.id)

      text = if content, do: %{"content" => content}, else: %{"body" => original.body}
      attrs = Map.put(text, "title", original.title)

      images =
        Repo.all(
          from a in Asset,
            where: a.note_id == ^original.id and a.id in ^asset_ids,
            order_by: a.id
        )
        |> Enum.map(&%{key: to_string(&1.id), filename: &1.filename, data: &1.data})

      insert_with_pictures(actor, note, attrs, images, "note_duplicate", %{
        "duplicate_of" => original.id
      })
    end
  end

  # The note, its pictures, its first version and its log entry, as one change.
  # The pictures in `attrs["content"]` point at `import:<key>`.
  defp insert_with_pictures(actor, note, attrs, images, action, details) do
    changeset = %{note | owner_id: actor.id, updated_by_id: actor.id} |> Note.changeset(attrs)

    Multi.new()
    |> Multi.insert(:note, changeset)
    |> Multi.run(:assets, fn repo, %{note: note} -> import_assets(repo, actor, note, images) end)
    |> Multi.run(:linked, fn repo, %{note: note, assets: assets} ->
      link_pictures(repo, note, attrs["content"], assets)
    end)
    |> Multi.insert(:version, fn %{linked: note} ->
      closed_version(actor, note, "create", nil)
    end)
    |> Audit.log_multi(:log, actor, action, fn %{linked: note} ->
      [note_id: note.id, details: Map.put(details, "new", snapshot(note))]
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{linked: note}} ->
        {:ok, note}

      {:error, step, %Ecto.Changeset{} = changeset, _} when step in [:note, :linked] ->
        {:error, changeset}

      {:error, :assets, message, _} when is_binary(message) ->
        {:error, message}

      {:error, step, reason, _} ->
        not_saved(String.replace_prefix(action, "note_", ""), nil, step, reason)
    end
  end

  defp import_assets(repo, actor, note, images) do
    assets =
      for %{key: key, filename: filename, data: data} <- images,
          {:ok, asset} <- [new_asset(actor, note, filename, data)],
          do: {key, asset}

    with :ok <- Pictures.check_room(repo, note.id, for({_, a} <- assets, do: a.byte_size)) do
      Enum.reduce_while(assets, {:ok, %{}}, fn {key, asset}, {:ok, ids} ->
        case repo.insert(asset) do
          {:ok, asset} -> {:cont, {:ok, Map.put(ids, key, asset.id)}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
    end
  end

  defp new_asset(actor, note, filename, data) do
    with :ok <- check_size(data),
         {:ok, type} <- image_type(data) do
      {:ok,
       %Asset{
         note_id: note.id,
         user_id: actor.id,
         filename: filename |> Path.basename() |> String.slice(0, 255),
         content_type: type,
         byte_size: byte_size(data),
         data: data
       }}
    end
  end

  # The pictures can only be linked once they are saved and have IDs.
  defp link_pictures(_repo, note, _content, assets) when assets == %{}, do: {:ok, note}

  defp link_pictures(repo, note, content, assets) do
    content = relink(content, note.id, assets)
    note |> Note.changeset(%{"content" => content}) |> repo.update()
  end

  defp relink(
         %{"type" => "image", "attrs" => %{"src" => "import:" <> key} = attrs} = node,
         note_id,
         assets
       ) do
    case assets do
      %{^key => id} -> %{node | "attrs" => %{attrs | "src" => "/notes/#{note_id}/assets/#{id}"}}
      _ -> node
    end
  end

  defp relink(%{"content" => children} = node, note_id, assets) when is_list(children),
    do: %{node | "content" => Enum.map(children, &relink(&1, note_id, assets))}

  defp relink(node, _note_id, _assets), do: node

  # The reverse, for a copy: this note's pictures point at `import:<asset id>`
  # again. Returns the text and the ids of the pictures in it.
  defp unlink_pictures(
         %{"type" => "image", "attrs" => %{"src" => src} = attrs} = node,
         note_id
       )
       when is_binary(src) do
    prefix = "/notes/#{note_id}/assets/"

    with true <- String.starts_with?(src, prefix),
         {id, ""} <- src |> String.replace_prefix(prefix, "") |> Integer.parse() do
      {%{node | "attrs" => %{attrs | "src" => "import:#{id}"}}, [id]}
    else
      _ -> {node, []}
    end
  end

  defp unlink_pictures(%{"content" => children} = node, note_id) when is_list(children) do
    {children, ids} = children |> Enum.map(&unlink_pictures(&1, note_id)) |> Enum.unzip()
    {%{node | "content" => children}, Enum.concat(ids)}
  end

  defp unlink_pictures(node, _note_id), do: {node, []}

  # A step after the note itself failed (its history or its log entry): the
  # transaction rolled back, so nothing was saved. The reason is logged (no
  # note text) and the caller gets {:error, {:not_saved, step}} to retry.
  defp not_saved(action, note_id, step, reason) do
    Logger.error(
      "note #{action} not saved: step #{step} failed for note #{inspect(note_id)}: " <>
        describe_failure(reason)
    )

    {:error, {:not_saved, step}}
  end

  defp describe_failure(%Ecto.Changeset{errors: errors}) do
    Enum.map_join(errors, ", ", fn {field, {message, _opts}} -> "#{field} #{message}" end)
  end

  defp describe_failure(reason), do: inspect(reason, limit: 5, printable_limit: 80)

  @doc """
  Updates a note the actor may edit, as one finished change: the log entry
  records the old and new value of each field that changed, and the change is
  added to the version history. Saving without changes writes nothing.
  """
  @spec update_note(Notepad.Accounts.User.t(), term(), map()) ::
          {:ok, Note.t()}
          | {:error, :not_found | :forbidden | {:not_saved, atom()}}
          | {:error, Ecto.Changeset.t()}
  def update_note(actor, id, attrs) do
    with {:ok, note} <- fetch(id),
         :ok <- authorize_logged(actor, :edit_note, note) do
      do_update(actor, note, attrs, "edit", %{})
    end
  end

  defp do_update(actor, note, attrs, kind, extra) do
    close_note_edits(note.id)
    note = Repo.reload!(note)
    changeset = note |> change_note(attrs) |> Ecto.Changeset.put_change(:updated_by_id, actor.id)
    changed = changed_fields(changeset)

    if changeset.valid? and changed == [] and not Map.has_key?(changeset.changes, :content) do
      {:ok, note}
    else
      Multi.new()
      |> Multi.update(:note, Ecto.Changeset.optimistic_lock(changeset, :lock_version))
      |> Multi.insert(:version, fn %{note: updated} ->
        closed_version(actor, updated, kind, base(note))
      end)
      |> Audit.log_multi(:log, actor, "note_update", fn %{note: updated} ->
        details =
          changed
          |> Map.new(fn field ->
            {to_string(field), Change.details(Map.get(note, field), Map.get(updated, field))}
          end)
          |> Map.put("title_now", updated.title)
          |> Map.merge(extra)
          |> then(&if(changed == [], do: Map.put(&1, "format_only", true), else: &1))

        [note_id: note.id, details: details]
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{note: note}} -> {:ok, note}
        {:error, :note, changeset, _} -> {:error, changeset}
        {:error, step, reason, _} -> not_saved(kind, note.id, step, reason)
      end
    end
  end

  defp changed_fields(changeset),
    do: Enum.filter(@logged_fields, &Map.has_key?(changeset.changes, &1))

  defp closed_version(actor, note, kind, base) do
    now = DateTime.utc_now()

    %Version{
      note_id: note.id,
      user_id: actor.id,
      username: actor.username,
      title: note.title,
      body: note.body,
      amount_paise: note.amount_paise,
      content: note.content,
      base: base,
      kind: kind,
      closed_at: now
    }
  end

  # The values a version or a session started from.
  defp base(note) do
    note |> snapshot() |> Map.put("content", note.content)
  end

  @doc """
  Saves what the user has typed so far (the editor calls this a moment after
  typing stops). The note, the actor's open edit session on it and a
  `note_update` log entry for this save are written in one transaction.

  `lock_version` is the version of the note the editor started from. If
  someone else saved the note since then, nothing is saved and
  `{:error, {:conflict, username}}` names who did, so the user can choose.
  """
  @spec autosave(Notepad.Accounts.User.t(), term(), map(), term()) ::
          {:ok, Note.t()}
          | {:error, :not_found | :forbidden | {:conflict, String.t()} | {:not_saved, atom()}}
          | {:error, Ecto.Changeset.t()}
  def autosave(actor, id, attrs, lock_version) do
    with {:ok, note} <- fetch(id),
         :ok <- authorize_logged(actor, :edit_note, note),
         :ok <- check_lock(note, lock_version) do
      changeset = change_note(note, attrs)

      cond do
        not changeset.valid? ->
          {:error, changeset}

        Map.drop(changeset.changes, [:amount]) == %{} ->
          {:ok, note}

        true ->
          changeset =
            changeset
            |> Ecto.Changeset.put_change(:updated_by_id, actor.id)
            |> Ecto.Changeset.optimistic_lock(:lock_version)

          Multi.new()
          |> Multi.update(:note, changeset, stale_error_field: :lock_version)
          |> Multi.run(:version, fn repo, %{note: updated} ->
            save_session(repo, actor, note, updated)
          end)
          |> Audit.log_multi(:log, actor, "note_update", fn %{note: updated, version: version} ->
            [note_id: note.id, session_id: version.id, details: save_details(note, updated)]
          end)
          |> Repo.transaction()
          |> case do
            {:ok, %{note: updated}} ->
              {:ok, updated}

            {:error, :note, %Ecto.Changeset{errors: errors} = changeset, _} ->
              if Keyword.has_key?(errors, :lock_version),
                do: conflict(note.id),
                else: {:error, changeset}

            {:error, step, reason, _} ->
              not_saved("autosave", note.id, step, reason)
          end
      end
    end
  end

  # The log entry of one autosave: what this save changed in each field, or
  # "format_only" when only the formatting did.
  defp save_details(before, updated) do
    changed = Enum.filter(@logged_fields, &(Map.get(before, &1) != Map.get(updated, &1)))

    changed
    |> Map.new(fn field ->
      {to_string(field), Change.details(Map.get(before, field), Map.get(updated, field))}
    end)
    |> Map.put("title_now", updated.title)
    |> then(&if(changed == [], do: Map.put(&1, "format_only", true), else: &1))
  end

  defp check_lock(_note, nil), do: :ok

  defp check_lock(note, lock_version) do
    case Integer.parse(to_string(lock_version)) do
      {n, ""} when n == note.lock_version -> :ok
      _ -> conflict(note.id)
    end
  end

  defp conflict(note_id) do
    note = Note |> Repo.get(note_id) |> Repo.preload(:updated_by)
    name = (note && note.updated_by && note.updated_by.username) || "someone else"
    {:error, {:conflict, name}}
  end

  defp save_session(repo, actor, before, updated) do
    snapshot = %{
      title: updated.title,
      body: updated.body,
      amount_paise: updated.amount_paise,
      content: updated.content
    }

    case open_session(repo, updated.id, actor.id) do
      nil ->
        %Version{
          note_id: updated.id,
          user_id: actor.id,
          username: actor.username,
          base: base(before),
          kind: "edit"
        }
        |> Ecto.Changeset.change(snapshot)
        |> repo.insert()

      version ->
        version
        |> Ecto.Changeset.change(snapshot)
        |> Ecto.Changeset.force_change(:updated_at, DateTime.utc_now())
        |> repo.update()
    end
  end

  defp open_session(repo, note_id, user_id) do
    repo.one(
      from v in Version,
        where: v.note_id == ^note_id and v.user_id == ^user_id and is_nil(v.closed_at),
        order_by: [desc: v.id],
        limit: 1
    )
  end

  @doc """
  Ends the user's edit session on a note (they left it). Its saves are
  already logged. Does nothing if there is no open session.
  """
  @spec close_edits(term(), integer()) :: :ok
  def close_edits(note_id, user_id) do
    from(v in Version,
      where: v.note_id == ^note_id and v.user_id == ^user_id and is_nil(v.closed_at)
    )
    |> Repo.all()
    |> Enum.each(&close_version/1)
  end

  @doc """
  Ends every edit session with no typing for two minutes before `now`. Run
  regularly by `Notepad.Notes.EditSweeper`, and at start to finish the
  sessions a crash or power cut left open.
  """
  @spec close_idle_edits(DateTime.t()) :: non_neg_integer()
  def close_idle_edits(now \\ DateTime.utc_now()) do
    cutoff = DateTime.add(now, -@idle_seconds, :second)

    from(v in Version, where: is_nil(v.closed_at) and v.updated_at <= ^cutoff)
    |> Repo.all()
    |> Enum.count(&(close_version(&1) == :closed))
  end

  # Every open session on a note, whoever it belongs to.
  defp close_note_edits(note_id) do
    from(v in Version, where: v.note_id == ^note_id and is_nil(v.closed_at))
    |> Repo.all()
    |> Enum.each(&close_version/1)
  end

  # Closing is done with a conditional update, so two processes closing the
  # same session (the sweeper and the editor) close it only once. Each save
  # was logged when it was made; only a session opened by an older version of
  # the app, which logged at the end instead, has its entry written here.
  defp close_version(%Version{} = version) do
    base = version.base || %{}
    changed = Enum.filter(@logged_fields, &(base[to_string(&1)] != Map.get(version, &1)))
    format_only = changed == [] and base["content"] != version.content

    Repo.transaction(fn ->
      now = DateTime.utc_now()

      {count, _} =
        Repo.update_all(
          from(v in Version, where: v.id == ^version.id and is_nil(v.closed_at)),
          set: [closed_at: now]
        )

      cond do
        count == 0 ->
          :already_closed

        changed == [] and not format_only ->
          # Typed and then put everything back: no version to keep. The
          # saves stay in the log.
          Repo.delete_all(from v in Version, where: v.id == ^version.id)
          :unchanged

        saves_logged?(version) ->
          :closed

        true ->
          details =
            changed
            |> Map.new(fn field ->
              key = to_string(field)
              {key, Change.details(base[key], Map.get(version, field))}
            end)
            |> Map.merge(%{
              "title_now" => version.title,
              "session" => %{
                "from" => DateTime.to_iso8601(version.inserted_at),
                "to" => DateTime.to_iso8601(version.updated_at)
              }
            })
            |> then(&if(format_only, do: Map.put(&1, "format_only", true), else: &1))

          {:ok, _} =
            Audit.log(%{id: version.user_id, username: version.username}, "note_update",
              note_id: version.note_id,
              details: details
            )

          :closed
      end
    end)
    |> case do
      {:ok, result} -> result
      {:error, _} -> :error
    end
  end

  # Whether the session's saves were logged as they were made.
  defp saves_logged?(version) do
    Repo.exists?(from e in Notepad.Audit.Entry, where: e.session_id == ^version.id)
  end

  @doc "A note's version history, newest first."
  @spec list_versions(Notepad.Accounts.User.t(), term()) ::
          {:ok, [Version.t()]} | {:error, :not_found | :forbidden}
  def list_versions(actor, note_id) do
    with {:ok, note} <- fetch(note_id),
         :ok <- authorize_logged(actor, :view_note, note) do
      {:ok,
       Repo.all(
         from v in Version,
           where: v.note_id == ^note.id,
           order_by: [desc: v.updated_at, desc: v.id],
           limit: 200
       )}
    end
  end

  @doc "One version of a note the actor may view."
  @spec get_version(Notepad.Accounts.User.t(), term()) ::
          {:ok, Version.t()} | {:error, :not_found | :forbidden}
  def get_version(actor, version_id) do
    with {:ok, version} <- fetch_version(version_id),
         {:ok, note} <- fetch(version.note_id),
         :ok <- authorize_logged(actor, :view_note, note) do
      {:ok, version}
    end
  end

  @doc """
  Puts a note back the way it was in an earlier version. This is an ordinary
  change: logged, and added to the history as a `"restore"` version.
  """
  @spec restore_version(Notepad.Accounts.User.t(), term()) ::
          {:ok, Note.t()} | {:error, :not_found | :forbidden} | {:error, Ecto.Changeset.t()}
  def restore_version(actor, version_id) do
    with {:ok, version} <- fetch_version(version_id),
         {:ok, note} <- fetch(version.note_id),
         :ok <- authorize_logged(actor, :edit_note, note) do
      attrs =
        %{
          "title" => version.title,
          "amount" => Notepad.Money.to_input(version.amount_paise)
        }
        |> Map.merge(
          if version.content,
            do: %{"content" => version.content},
            else: %{"body" => version.body}
        )

      do_update(actor, note, attrs, "restore", %{
        "restored_from" => %{
          "version_id" => version.id,
          "by" => version.username,
          "at" => DateTime.to_iso8601(version.updated_at)
        }
      })
    end
  end

  defp fetch_version(id) do
    with {int, ""} <- Integer.parse(to_string(id)),
         %Version{} = version <- Repo.get(Version, int) do
      {:ok, version}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "Pins or unpins a note for the actor only. Returns whether it is now pinned."
  @spec toggle_pin(Notepad.Accounts.User.t(), term()) ::
          {:ok, boolean()} | {:error, :not_found | :forbidden}
  def toggle_pin(actor, note_id), do: toggle_mark(actor, note_id, :pinned_at)

  @doc "Stars or unstars a note for the actor only. Returns whether it is now starred."
  @spec toggle_star(Notepad.Accounts.User.t(), term()) ::
          {:ok, boolean()} | {:error, :not_found | :forbidden}
  def toggle_star(actor, note_id), do: toggle_mark(actor, note_id, :starred_at)

  defp toggle_mark(actor, note_id, field) do
    with {:ok, note} <- fetch(note_id),
         :ok <- authorize_logged(actor, :view_note, note) do
      mark = Repo.get_by(Mark, user_id: actor.id, note_id: note.id) || %Mark{}
      value = if Map.get(mark, field), do: nil, else: DateTime.utc_now()

      {:ok, _} =
        mark
        |> Ecto.Changeset.change(%{user_id: actor.id, note_id: note.id})
        |> Ecto.Changeset.put_change(field, value)
        |> Repo.insert_or_update()

      {:ok, value != nil}
    end
  end

  @doc "Whether the actor has put their list in an order of their own (`move_note/4`)."
  @spec own_order?(Notepad.Accounts.User.t()) :: boolean()
  def own_order?(%{id: user_id}),
    do: Repo.exists?(from m in Mark, where: m.user_id == ^user_id and not is_nil(m.position))

  @doc """
  Moves a note in the actor's own order of the list, to just above
  (`{:above, other_id}`) or just below (`{:below, other_id}`) another note.

  The first move takes the order the list is in, `sort` (as in `list_notes/3`),
  as the user's own; later ones change that order, whatever `sort` is. Returns
  how many notes are above the moved one.
  """
  @spec move_note(
          Notepad.Accounts.User.t(),
          term(),
          {:above | :below, term()},
          String.t() | nil
        ) :: {:ok, non_neg_integer()} | {:error, :not_found | :forbidden}
  def move_note(actor, id, {side, other_id}, sort) when side in [:above, :below] do
    with {:ok, note} <- fetch(id),
         :ok <- authorize_logged(actor, :view_note, note),
         {:ok, other} <- fetch(other_id),
         :ok <- authorize_logged(actor, :view_note, other) do
      Repo.transaction(fn ->
        place_new_notes(actor, sort)
        if note.id != other.id, do: put_beside(actor, note.id, side, other.id)

        position = Repo.one!(from m in own_marks(actor), where: m.note_id == ^note.id).position

        Repo.aggregate(
          from(n in visible_to(actor),
            join: m in subquery(own_marks(actor)),
            on: m.note_id == n.id,
            where: m.position > ^position
          ),
          :count
        )
      end)
    end
  end

  defp own_marks(actor), do: from(m in Mark, where: m.user_id == ^actor.id)

  # Every note the user sees gets a place: those without one go on top of the
  # rest, in the order the list shows them.
  defp place_new_notes(actor, sort) do
    sort = if own_order?(actor), do: "mine", else: sort

    ids =
      Repo.all(
        from n in visible_to(actor),
          join: o in assoc(n, :owner),
          left_join: m in Mark,
          on: m.note_id == n.id and m.user_id == ^actor.id,
          where: is_nil(m.position),
          order_by: ^order(sort),
          select: n.id
      )

    top = Repo.aggregate(own_marks(actor), :max, :position) || 0
    now = DateTime.utc_now()

    ids
    |> Enum.reverse()
    |> Enum.with_index(top + 1)
    |> Enum.map(fn {id, position} ->
      %{
        user_id: actor.id,
        note_id: id,
        position: position,
        inserted_at: now,
        updated_at: now
      }
    end)
    |> Enum.chunk_every(500)
    |> Enum.each(
      &Repo.insert_all(Mark, &1,
        on_conflict: {:replace, [:position, :updated_at]},
        conflict_target: [:user_id, :note_id]
      )
    )
  end

  # The notes above the free place move up by one.
  defp put_beside(actor, note_id, side, other_id) do
    other = Repo.one!(from m in own_marks(actor), where: m.note_id == ^other_id).position
    place = if side == :above, do: other + 1, else: other

    Repo.update_all(from(m in own_marks(actor), where: m.position >= ^place),
      inc: [position: 1]
    )

    Repo.update_all(from(m in own_marks(actor), where: m.note_id == ^note_id),
      set: [position: place, updated_at: DateTime.utc_now()]
    )
  end

  @doc """
  Adds an image to a note the actor may edit. Only PNG, JPEG, GIF and WebP
  images up to 5 MB are taken; the type is read from the file's first bytes,
  never from its name. A picture that does not fit any more is refused
  (`Notepad.Notes.Pictures`).
  """
  @spec add_asset(Notepad.Accounts.User.t(), term(), %{filename: String.t(), data: binary()}) ::
          {:ok, Asset.t()} | {:error, :not_found | :forbidden | String.t()}
  def add_asset(actor, note_id, %{filename: filename, data: data}) when is_binary(data) do
    with {:ok, note} <- fetch(note_id),
         :ok <- authorize_logged(actor, :edit_note, note),
         {:ok, asset} <- new_asset(actor, note, filename, data) do
      Repo.transaction(fn ->
        # The note is locked, so two pictures added at once are both counted.
        locked = from(n in Note, where: n.id == ^note.id, select: n.id) |> Repo.for_update()

        with id when is_integer(id) <- Repo.one(locked) || {:error, :not_found},
             :ok <- Pictures.check_room(Repo, note.id, [asset.byte_size]),
             {:ok, asset} <- Repo.insert(asset) do
          asset
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end
  end

  defp check_size(data) when byte_size(data) == 0, do: {:error, "The file is empty."}

  defp check_size(data) when byte_size(data) > @asset_max_bytes,
    do: {:error, "Images can be at most 5 MB."}

  defp check_size(_), do: :ok

  @doc false
  def image_type(<<0x89, "PNG\r\n", 0x1A, "\n", _::binary>>), do: {:ok, "image/png"}
  def image_type(<<0xFF, 0xD8, 0xFF, _::binary>>), do: {:ok, "image/jpeg"}
  def image_type(<<"GIF87a", _::binary>>), do: {:ok, "image/gif"}
  def image_type(<<"GIF89a", _::binary>>), do: {:ok, "image/gif"}
  def image_type(<<"RIFF", _::binary-size(4), "WEBP", _::binary>>), do: {:ok, "image/webp"}
  def image_type(_), do: {:error, "Only PNG, JPEG, GIF and WebP images can be added."}

  @doc "The maximum size of one image, in bytes."
  def asset_max_bytes, do: @asset_max_bytes

  @doc "A note's images, newest first, without their bytes."
  @spec list_assets(Notepad.Accounts.User.t(), term()) ::
          {:ok, [Asset.t()]} | {:error, :not_found | :forbidden}
  def list_assets(actor, note_id) do
    with {:ok, note} <- fetch(note_id),
         :ok <- authorize_logged(actor, :view_note, note) do
      {:ok,
       Repo.all(
         from a in Asset,
           where: a.note_id == ^note.id,
           order_by: [desc: a.id],
           select:
             struct(a, [
               :id,
               :note_id,
               :user_id,
               :filename,
               :content_type,
               :byte_size,
               :inserted_at
             ])
       )}
    end
  end

  @doc "One image, with its bytes, from a note the actor may view."
  @spec get_asset(Notepad.Accounts.User.t(), term(), term()) ::
          {:ok, Asset.t()} | {:error, :not_found | :forbidden}
  def get_asset(actor, note_id, id) do
    with {:ok, note} <- fetch(note_id),
         :ok <- authorize_logged(actor, :view_note, note),
         {int, ""} <- Integer.parse(to_string(id)),
         %Asset{} = asset <- Repo.get_by(Asset, id: int, note_id: note.id) do
      {:ok, asset}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  @doc "Deletes a note the actor may delete. The log keeps a copy of its last values."
  @spec delete_note(Notepad.Accounts.User.t(), term()) ::
          {:ok, Note.t()} | {:error, :not_found | :forbidden}
  def delete_note(actor, id) do
    with {:ok, note} <- fetch(id),
         :ok <- authorize_logged(actor, :delete_note, note) do
      close_note_edits(note.id)
      note = Repo.reload!(note)

      {:ok, %{note: deleted}} =
        Multi.new()
        |> Multi.delete(:note, note)
        |> Audit.log_multi(:log, actor, "note_delete", fn _ ->
          [note_id: note.id, details: %{"old" => snapshot(note)}]
        end)
        |> Repo.transaction()

      {:ok, deleted}
    end
  end

  defp fetch(id) do
    with {int, ""} <- Integer.parse(to_string(id)),
         %Note{} = note <- Repo.get(Note, int) do
      {:ok, note}
    else
      _ -> {:error, :not_found}
    end
  end

  defp authorize_logged(actor, action, note) do
    case Authz.authorize(actor, action, note) do
      :ok ->
        :ok

      {:error, :forbidden} = error ->
        Audit.log(actor, "access_denied",
          note_id: note.id,
          details: %{"attempted" => to_string(action)}
        )

        error
    end
  end

  defp snapshot(note) do
    note |> Map.take(@logged_fields) |> Map.new(fn {k, v} -> {to_string(k), v} end)
  end
end
