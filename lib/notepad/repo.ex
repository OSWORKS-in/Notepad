defmodule Notepad.Repo do
  @moduledoc """
  The Ecto repository.

  The adapter is chosen by configuration only (NFR-13): `NOTEPAD_DB=sqlite` (the
  default, for the desktop edition) or `NOTEPAD_DB=postgres` (the hosted edition).
  See `config/config.exs`.

  Application code never contains database-specific SQL. The two places where the
  databases genuinely behave differently are kept in this module:

    * `snapshot_transaction/1` - a read transaction that sees one consistent
      snapshot of every table (used by backups).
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

  On SQLite every transaction is `IMMEDIATE` (see config), which serialises it
  with writers, so the snapshot is consistent. On PostgreSQL the transaction is
  switched to `REPEATABLE READ`, so every statement sees the same snapshot.
  """
  @spec snapshot_transaction((-> result), keyword()) :: {:ok, result} | {:error, term()}
        when result: var
  def snapshot_transaction(fun, opts \\ []) when is_function(fun, 0) do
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
