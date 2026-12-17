defmodule Notepad.DataFilesTest do
  use ExUnit.Case, async: true

  alias Notepad.DataFiles

  @moduletag :tmp_dir

  defp mode(path), do: Bitwise.band(File.stat!(path).mode, 0o7777)

  defp journal_mode(db) do
    {:ok, conn} = Exqlite.Sqlite3.open(db)
    {:ok, stmt} = Exqlite.Sqlite3.prepare(conn, "PRAGMA journal_mode")
    {:row, [jm]} = Exqlite.Sqlite3.step(conn, stmt)
    :ok = Exqlite.Sqlite3.release(conn, stmt)
    :ok = Exqlite.Sqlite3.close(conn)
    jm
  end

  test "creates a missing database as group read-write, closed to others", %{tmp_dir: dir} do
    db = Path.join(dir, "notepad.db")

    assert DataFiles.prepare(db) == :ok
    assert mode(db) == 0o660
  end

  test "creates a missing database already in WAL mode", %{tmp_dir: dir} do
    db = Path.join(dir, "notepad.db")

    assert DataFiles.prepare(db) == :ok
    assert journal_mode(db) == "wal"
  end

  test "leaves the journal mode of an existing database alone", %{tmp_dir: dir} do
    db = Path.join(dir, "notepad.db")
    File.write!(db, "")

    assert DataFiles.prepare(db) == :ok
    assert journal_mode(db) == "delete"
  end

  test "repairs a database and its -wal and -shm files that SQLite made 0640/0644",
       %{tmp_dir: dir} do
    db = Path.join(dir, "notepad.db")

    for {suffix, m} <- [{"", 0o640}, {"-wal", 0o644}, {"-shm", 0o640}] do
      File.write!(db <> suffix, "x")
      File.chmod!(db <> suffix, m)
    end

    assert DataFiles.prepare(db) == :ok
    assert File.read!(db) == "x"
    for suffix <- ["", "-wal", "-shm"], do: assert(mode(db <> suffix) == 0o660)
  end

  test "an existing SQLite database opens and keeps its data", %{tmp_dir: dir} do
    db = Path.join(dir, "notepad.db")
    :ok = DataFiles.prepare(db)

    {:ok, conn} = Exqlite.Sqlite3.open(db)
    :ok = Exqlite.Sqlite3.execute(conn, "create table t (x integer); insert into t values (7)")
    :ok = Exqlite.Sqlite3.close(conn)

    assert DataFiles.prepare(db) == :ok
    {:ok, conn} = Exqlite.Sqlite3.open(db)
    {:ok, stmt} = Exqlite.Sqlite3.prepare(conn, "select x from t")
    assert {:row, [7]} = Exqlite.Sqlite3.step(conn, stmt)
    :ok = Exqlite.Sqlite3.release(conn, stmt)
    :ok = Exqlite.Sqlite3.close(conn)
  end
end
