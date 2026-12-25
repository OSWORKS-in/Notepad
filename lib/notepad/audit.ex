defmodule Notepad.Audit do
  @moduledoc """
  The activity log (FR-12, FR-13, FR-14).

  The log is append-only: this module has functions to add entries and to read
  them, and none to change or delete them. Note changes are logged in the same
  database transaction as the change itself through `log_multi/5`, so a note is
  never saved without its log entry, or the other way round.

  Each entry names the system of the desktop it was written on (`os`).

  `details` holds what changed, e.g. for an edit
  `%{"title" => %{"old" => "Rent", "new" => "Rent (Dec)"}}`. Of a long text only
  the part that changed is kept (`Notepad.Audit.Change`).
  """

  import Ecto.Query
  alias Ecto.Multi
  alias Notepad.{Authz, Desktop, LocalTime, Paging, Repo}
  alias Notepad.Audit.Entry

  @typedoc "Who did it: a user, a username that may not exist (failed sign-in), or the system."
  @type actor ::
          Notepad.Accounts.User.t() | %{id: integer() | nil, username: String.t()} | :system

  @doc "Writes one entry now, outside any other transaction."
  @spec log(actor(), String.t(), keyword()) :: {:ok, Entry.t()} | {:error, Ecto.Changeset.t()}
  def log(actor, action, opts \\ []) do
    actor |> entry_changeset(action, opts) |> Repo.insert()
  end

  @doc """
  Adds an entry to `multi`. `fun` receives the earlier results of the multi and
  returns options: `:note_id` and `:details`.
  """
  @spec log_multi(Multi.t(), atom(), actor(), String.t(), (map() -> keyword())) :: Multi.t()
  def log_multi(multi, name, actor, action, fun) when is_function(fun, 1) do
    Multi.insert(multi, name, fn changes -> entry_changeset(actor, action, fun.(changes)) end)
  end

  @doc false
  def entry_changeset(actor, action, opts) when is_binary(action) do
    true = action in Entry.actions()
    {user_id, username} = who(actor)

    Ecto.Changeset.change(%Entry{}, %{
      user_id: user_id,
      username: String.slice(username, 0, 64),
      action: action,
      note_id: opts[:note_id],
      session_id: opts[:session_id],
      os: Desktop.os(),
      details: opts[:details] || %{}
    })
  end

  defp who(:system), do: {nil, "system"}
  defp who(%{id: id, username: username}), do: {id, username || ""}

  @doc """
  Lists entries for an Admin, newest first.

  Paging counts *rows*: an entry, or all the saves of one edit session (the
  entries sharing a `session_id`), which are always on the same page and
  count as one. `total_count` is the number of rows; `entries` holds every
  entry of the page's rows.

  Filters (all optional): `"user_id"`, `"action"`, `"from"` and `"to"` (local
  dates, `YYYY-MM-DD`, inclusive), `"page"`.
  """
  @spec list(Notepad.Accounts.User.t(), map(), keyword()) ::
          {:ok, Paging.page(Entry.t())} | {:error, :forbidden}
  def list(actor, filters, opts \\ []) do
    with :ok <- Authz.authorize(actor, :view_activity) do
      query = filtered(filters)

      # A row's key: the session id, or minus the entry's id when it has none.
      rows =
        from e in query,
          group_by: fragment("COALESCE(?, -?)", e.session_id, e.id),
          select: %{key: fragment("COALESCE(?, -?)", e.session_id, e.id)}

      ordered =
        from e in query,
          group_by: fragment("COALESCE(?, -?)", e.session_id, e.id),
          order_by: [desc: max(e.inserted_at), desc: max(e.id)],
          select: fragment("COALESCE(?, -?)", e.session_id, e.id)

      page =
        Paging.paginate(
          ordered,
          subquery(rows),
          filters["page"],
          Keyword.get(opts, :per_page, 50)
        )

      session_ids = for key <- page.entries, key > 0, do: key
      entry_ids = for key <- page.entries, key < 0, do: -key

      entries =
        Repo.all(
          from e in query,
            where: e.session_id in ^session_ids or e.id in ^entry_ids,
            order_by: [desc: e.inserted_at, desc: e.id]
        )

      {:ok, %{page | entries: entries}}
    end
  end

  @doc "The newest entry with `action`, or nil. Admins only."
  @spec last_entry(Notepad.Accounts.User.t(), String.t()) ::
          {:ok, Entry.t() | nil} | {:error, :forbidden}
  def last_entry(actor, action) when is_binary(action) do
    with :ok <- Authz.authorize(actor, :view_activity) do
      {:ok,
       Repo.one(
         from e in Entry,
           where: e.action == ^action,
           order_by: [desc: e.inserted_at, desc: e.id],
           limit: 1
       )}
    end
  end

  @doc "When each user last signed in, as `%{user_id => DateTime}`. Admins only."
  @spec last_sign_ins(Notepad.Accounts.User.t()) :: {:ok, map()} | {:error, :forbidden}
  def last_sign_ins(actor) do
    with :ok <- Authz.authorize(actor, :view_activity) do
      {:ok,
       from(e in Entry,
         where: e.action == "sign_in" and not is_nil(e.user_id),
         group_by: e.user_id,
         select: {e.user_id, max(e.inserted_at)}
       )
       |> Repo.all()
       |> Map.new(fn {id, at} -> {id, to_utc(at)} end)}
    end
  end

  @doc """
  The newest sign-ins and failed sign-ins on `user`'s own account, newest
  first. Anyone may read their own; it shows nobody else's.
  """
  @spec own_recent_sign_ins(Notepad.Accounts.User.t(), pos_integer()) :: [Entry.t()]
  def own_recent_sign_ins(%{id: user_id}, limit \\ 5) when is_integer(limit) and limit > 0 do
    Repo.all(
      from e in Entry,
        where: e.user_id == ^user_id and e.action in ["sign_in", "sign_in_failed"],
        order_by: [desc: e.inserted_at, desc: e.id],
        limit: ^limit
    )
  end

  # SQLite gives max() of a timestamp back as text.
  defp to_utc(%DateTime{} = at), do: at
  defp to_utc(%NaiveDateTime{} = at), do: DateTime.from_naive!(at, "Etc/UTC")

  defp to_utc(text) when is_binary(text) do
    case DateTime.from_iso8601(text) do
      {:ok, at, _} -> at
      _ -> text |> NaiveDateTime.from_iso8601!() |> DateTime.from_naive!("Etc/UTC")
    end
  end

  defp filtered(filters) do
    Enum.reduce(filters, from(e in Entry), fn
      {"user_id", value}, q ->
        case Integer.parse(to_string(value)) do
          {id, ""} -> where(q, [e], e.user_id == ^id)
          _ -> q
        end

      {"action", action}, q when is_binary(action) and action != "" ->
        where(q, [e], e.action == ^action)

      {"from", date}, q ->
        case parse_date(date) do
          {:ok, d} -> where(q, [e], e.inserted_at >= ^LocalTime.start_of_local_day(d))
          :error -> q
        end

      {"to", date}, q ->
        case parse_date(date) do
          {:ok, d} ->
            where(q, [e], e.inserted_at < ^LocalTime.start_of_local_day(Date.add(d, 1)))

          :error ->
            q
        end

      _, q ->
        q
    end)
  end

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, d} -> {:ok, d}
      _ -> :error
    end
  end

  defp parse_date(_), do: :error
end
