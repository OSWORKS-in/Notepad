defmodule Notepad.RepoMigrateTest do
  # A fresh install runs every migration in one go on a new database file.
  # On SQLite this must work on the connection count Repo.migrate/0 uses: with
  # more than one, the drop of the old contact columns failed with
  # "no such column" and the app would not start.
  use ExUnit.Case, async: true

  @moduletag :tmp_dir
  if Notepad.Repo.kind() != :sqlite, do: @moduletag(skip: "SQLite only")

  test "a new database takes every migration on the release's pool", %{tmp_dir: dir} do
    {:ok, pid} =
      Notepad.Repo.start_link(
        name: nil,
        database: Path.join(dir, "fresh.db"),
        pool: DBConnection.ConnectionPool,
        pool_size: Notepad.Repo.migration_pool_size()
      )

    Notepad.Repo.put_dynamic_repo(pid)

    # A note written with 0.7.0 before the search had its own column.
    Ecto.Migrator.run(Notepad.Repo, :up, to: 20_261_223_091_401, dynamic_repo: pid, log: false)

    for sql <- [
          "INSERT INTO users (id, username, hashed_password, role, inserted_at, updated_at) " <>
            "VALUES (1, 'anu', 'x', 'admin', '2026-12-24T00:00:00.000000', '2026-12-24T00:00:00.000000')",
          "INSERT INTO notes (title, body, owner_id, inserted_at, updated_at) " <>
            "VALUES ('ÄRZTE', 'Rent PAID', 1, '2026-12-24T00:00:00.000000', '2026-12-24T00:00:00.000000')"
        ],
        do: Notepad.Repo.query!(sql)

    Ecto.Migrator.run(Notepad.Repo, :up, all: true, dynamic_repo: pid, log: false)

    assert Notepad.Repo.query!("SELECT search_text FROM notes").rows == [["ärzte\nrent paid"]]

    columns =
      Notepad.Repo.query!("SELECT name FROM pragma_table_info('users')").rows
      |> List.flatten()

    assert "username" in columns
    assert "bio" in columns
    refute "email" in columns
    refute "phone" in columns
    assert Ecto.Migrator.migrations(Notepad.Repo) |> Enum.all?(&match?({:up, _, _}, &1))

    Notepad.Repo.put_dynamic_repo(Notepad.Repo)
    Supervisor.stop(pid)
  end
end
