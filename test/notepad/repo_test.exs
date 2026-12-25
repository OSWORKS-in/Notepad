defmodule Notepad.RepoTest do
  # Two windows are two processes on one database file. The test sandbox gives
  # every test one connection, so this uses a database file of its own.
  use ExUnit.Case, async: true

  alias Notepad.Repo

  @moduletag :tmp_dir
  if Notepad.Repo.kind() != :sqlite, do: @moduletag(skip: "SQLite only")

  setup %{tmp_dir: dir} do
    {:ok, pid} =
      Repo.start_link(
        name: nil,
        database: Path.join(dir, "shared.db"),
        pool: DBConnection.ConnectionPool,
        pool_size: 2,
        busy_timeout: 200
      )

    Repo.put_dynamic_repo(pid)
    Repo.query!("CREATE TABLE things (name TEXT)")
    Repo.query!("INSERT INTO things VALUES ('first')")
    %{repo: pid}
  end

  test "others can save while a snapshot is read, and the snapshot does not change",
       %{repo: pid} do
    assert {:ok, :read} =
             Repo.snapshot_transaction(fn ->
               assert names() == ["first"]

               save =
                 Task.async(fn ->
                   Repo.put_dynamic_repo(pid)
                   Repo.transaction(fn -> Repo.query!("INSERT INTO things VALUES ('second')") end)
                 end)

               assert {:ok, _} = Task.await(save)
               assert names() == ["first"]
               :read
             end)

    assert names() == ["first", "second"]
  end

  defp names, do: List.flatten(Repo.query!("SELECT name FROM things ORDER BY rowid").rows)
end
