defmodule Notepad.Repo do
  @moduledoc """
  The Ecto repository.

  The adapter is chosen by configuration only (NFR-13): `NOTEPAD_DB=sqlite` (the
  default, for the desktop edition) or `NOTEPAD_DB=postgres` (the hosted edition).
  See `config/config.exs`.

  Application code never contains database-specific SQL. The three places where the
  databases genuinely behave differently are kept in this module:

    * `snapshot_transaction/1` - a read transaction that sees one consistent
      snapshot of every table (used by backups).
    * `for_update/1` - locks the rows a transaction is about to decide on.
    * `reset_sequences/1` - after a restore inserts rows with explicit ids,
      PostgreSQL sequences must be moved past them. SQLite needs nothing.
  """

  @kind Application.compile_env!(:notepad, :db)

  use Ecto.Repo,
    otp_app: :notepad,
    adapter:
      (case @kind do
         :sqlite -> Ecto.Adapters.SQLite3
         :postgres -> Ecto.Adapters.Postgres
       end)

  @doc "Returns `:sqlite` or `:postgres`."
  @spec kind() :: :sqlite | :postgres
  def kind, do: @kind

  @doc """
  Runs `fun` in a transaction that sees a single consistent snapshot.

  Use it only to read. Others can keep saving while it runs:

    * On SQLite it is a `DEFERRED` transaction. Other transactions are `IMMEDIATE`
      (see config): they take the write lock when they begin. This one never
      takes it, and in WAL mode it keeps seeing the data as it was at its first
      read.
    * On PostgreSQL it is switched to `REPEATABLE READ`, so every statement sees
      the same snapshot.
  """
  @spec snapshot_transaction((-> result), keyword()) :: {:ok, result} | {:error, term()}
        when result: var
  def snapshot_transaction(fun, opts \\ []) when is_function(fun, 0) do
    opts = if @kind == :sqlite, do: Keyword.put(opts, :mode, :deferred), else: opts

    transaction(
      fn ->
        # Off in tests only: the test sandbox runs everything inside a savepoint,
        # where PostgreSQL does not allow changing the isolation level.
        if @kind == :postgres and Application.get_env(:notepad, :snapshot_isolation, true) do
          query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
        end

        fun.()
      end,
      opts
    )
  end

  @doc """
  Locks the rows `query` reads until the transaction ends, so two transactions
  that check the same rows run one after the other. PostgreSQL needs
  `FOR UPDATE`; on SQLite a transaction already holds the only write lock.
  """
  @spec for_update(Ecto.Queryable.t()) :: Ecto.Queryable.t()
  if @kind == :postgres do
    require Ecto.Query
    def for_update(query), do: Ecto.Query.lock(query, "FOR UPDATE")
  else
    def for_update(query), do: query
  end

  @doc """
  Brings the database up to date. The installed app calls this on start,
  before the supervision tree opens the Repo.

  On SQLite the migrations run on a single connection. Each SQLite connection
  keeps its own copy of the table layout, so with several connections an
  `ALTER TABLE` can run on one that has not seen an earlier migration's change
  and fail with "no such column" (this stopped a fresh install from starting).
  """
  @spec migrate() :: :ok
  def migrate do
    {:ok, _, _} =
      Ecto.Migrator.with_repo(__MODULE__, &Ecto.Migrator.run(&1, :up, all: true),
        pool_size: migration_pool_size()
      )

    :ok
  end

  @doc false
  # PostgreSQL keeps Ecto's default of 2 (one for the migration lock).
  @spec migration_pool_size() :: pos_integer()
  def migration_pool_size, do: if(@kind == :sqlite, do: 1, else: 2)

  @doc """
  Moves id sequences past the highest id in each table. Call it after inserting
  rows with explicit ids. A no-op on SQLite.
  """
  @spec reset_sequences([String.t()]) :: :ok
  def reset_sequences(tables) when is_list(tables) do
    if @kind == :postgres do
      for table <- tables do
        query!(
          "SELECT setval(pg_get_serial_sequence($1, 'id'), " <>
            "COALESCE((SELECT MAX(id) FROM #{quote_table(table)}), 1), " <>
            "(SELECT MAX(id) FROM #{quote_table(table)}) IS NOT NULL)",
          [table]
        )
      end
    end

    :ok
  end

  defp quote_table(table) do
    if Regex.match?(~r/^[a-z_]+$/, table), do: table, else: raise(ArgumentError, "bad table name")
  end
end
