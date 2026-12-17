defmodule Notepad.Notes do
  @moduledoc """
  Notes (FR-06 to FR-12).

  Every function takes the signed-in user (`actor`) and checks
  `Notepad.Authz` itself, so a forged request for someone else's note is
  refused here, not just hidden on screen (FR-07, FR-08). A refused attempt
  is written to the activity log.

  Every change is saved in one transaction together with its activity log
  entry (FR-12).
  """

  import Ecto.Query
  alias Ecto.Multi
  alias Notepad.{Audit, Authz, Paging, Repo}
  alias Notepad.Notes.Note

  @per_page 50
  @logged_fields [:title, :body, :amount_paise]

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
  Lists notes, newest first (FR-09). An Admin sees every note; a User sees only
  their own. `params` may hold `"q"` (search text, FR-10) and `"page"`.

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
          order_by: [desc: n.updated_at, desc: n.id],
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

  @doc false
  # The notes `actor` may see. Also used by the CSV export.
  def visible_to(actor) do
    if Authz.can?(actor, :list_all_notes, nil) do
      from(n in Note)
    else
      from(n in Note, where: n.owner_id == ^actor.id)
    end
  end

  # Case-insensitive search of title and body using only portable SQL: lower()
  # and LIKE with an explicit ESCAPE work the same on SQLite and PostgreSQL.
  defp search(query, q) when is_binary(q) do
    case String.trim(q) do
      "" ->
        query

      text ->
        pattern = "%" <> (text |> String.downcase() |> escape_like()) <> "%"

        where(
          query,
          [n],
          fragment("lower(?) LIKE ? ESCAPE '\\'", n.title, ^pattern) or
            fragment("lower(?) LIKE ? ESCAPE '\\'", n.body, ^pattern)
        )
    end
  end

  defp search(query, _), do: query

  defp escape_like(text), do: String.replace(text, ~r/([\\%_])/, "\\\\\\1")

  @doc "Loads a note the actor may view."
  @spec get_note(Notepad.Accounts.User.t(), term()) ::
          {:ok, Note.t()} | {:error, :not_found | :forbidden}
  def get_note(actor, id) do
    with {:ok, note} <- fetch(id),
         :ok <- authorize_logged(actor, :view_note, note) do
      {:ok, Repo.preload(note, :owner)}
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
          {:ok, Note.t()} | {:error, :forbidden} | {:error, Ecto.Changeset.t()}
  def create_note(actor, attrs) do
    with :ok <- Authz.authorize(actor, :create_note) do
      changeset = %Note{owner_id: actor.id} |> Note.changeset(attrs)

      Multi.new()
      |> Multi.insert(:note, changeset)
      |> Audit.log_multi(:log, actor, "note_create", fn %{note: note} ->
        [note_id: note.id, details: %{"new" => snapshot(note)}]
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{note: note}} -> {:ok, note}
        {:error, :note, changeset, _} -> {:error, changeset}
      end
    end
  end

  @doc """
  Updates a note the actor may edit. The log entry records the old and new value
  of each field that changed. Saving without changes writes nothing.
  """
  @spec update_note(Notepad.Accounts.User.t(), term(), map()) ::
          {:ok, Note.t()} | {:error, :not_found | :forbidden} | {:error, Ecto.Changeset.t()}
  def update_note(actor, id, attrs) do
    with {:ok, note} <- fetch(id),
         :ok <- authorize_logged(actor, :edit_note, note) do
      changeset = change_note(note, attrs)
      changed = Enum.filter(@logged_fields, &Map.has_key?(changeset.changes, &1))

      if changeset.valid? and changed == [] do
        {:ok, note}
      else
        Multi.new()
        |> Multi.update(:note, changeset)
        |> Audit.log_multi(:log, actor, "note_update", fn %{note: updated} ->
          details =
            Map.new(changed, fn field ->
              {to_string(field),
               %{"old" => Map.get(note, field), "new" => Map.get(updated, field)}}
            end)

          [note_id: note.id, details: Map.put(details, "title_now", updated.title)]
        end)
        |> Repo.transaction()
        |> case do
          {:ok, %{note: note}} -> {:ok, note}
          {:error, :note, changeset, _} -> {:error, changeset}
        end
      end
    end
  end

  @doc "Deletes a note the actor may delete. The log keeps a copy of its last values."
  @spec delete_note(Notepad.Accounts.User.t(), term()) ::
          {:ok, Note.t()} | {:error, :not_found | :forbidden}
  def delete_note(actor, id) do
    with {:ok, note} <- fetch(id),
         :ok <- authorize_logged(actor, :delete_note, note) do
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
