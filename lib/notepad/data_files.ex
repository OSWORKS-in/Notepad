defmodule Notepad.DataFiles do
  @moduledoc """
  Keeps the SQLite files writable by every OS user of the app (NFR-06, AT-12).

  Each OS user's backend runs with the `notepad` group and umask 007, so the
  files it makes should be group read-write. SQLite does not follow that: it
  creates a new database with mode 0644 (0640 after the umask), and its `-wal`
  and `-shm` files copy the database's mode. The first OS user to start the app
  would then own a database that the others can only read.

  So before the Repo starts, `prepare/1` creates the database file itself
  (an empty file is a valid empty SQLite database) and gives the group
  read-write on the database and its `-wal` and `-shm` files. Only the owner of
  a file may change its mode; files owned by someone else are left as they are,
  and the package's postinst repairs them on the next install or upgrade.
  """

  import Bitwise
  require Logger

  @group_rw 0o060
  @other_all 0o007

  @doc """
  Creates the database file if missing and makes it and its `-wal` and `-shm`
  files group read-write and closed to other users. Returns `:ok`.
  """
  @spec prepare(Path.t()) :: :ok
  def prepare(db_path) do
    create_if_missing(db_path)
    Enum.each([db_path, db_path <> "-wal", db_path <> "-shm"], &share_with_group/1)
  end

  @doc "Runs `prepare/1` for the installed app's SQLite database; does nothing otherwise."
  @spec prepare_installed() :: :ok
  def prepare_installed do
    # Only the SQLite config has a :database file path; PostgreSQL uses :url.
    # (Comparing Repo.__adapter__/0 instead is a compile-time constant and warns.)
    database = Application.get_env(:notepad, Notepad.Repo, [])[:database]

    if Application.get_env(:notepad, :data_dir) && is_binary(database) do
      prepare(database)
    else
      :ok
    end
  end

  defp create_if_missing(path) do
    case File.open(path, [:write, :exclusive]) do
      {:ok, io} -> File.close(io)
      {:error, :eexist} -> :ok
      {:error, reason} -> Logger.warning("could not create #{path}: #{inspect(reason)}")
    end
  end

  defp share_with_group(path) do
    with {:ok, %File.Stat{mode: mode}} <- File.stat(path),
         current = mode &&& 0o7777,
         wanted = (current ||| @group_rw) &&& bnot(@other_all),
         true <- wanted != current do
      case File.chmod(path, wanted) do
        :ok -> :ok
        {:error, reason} -> Logger.warning("could not share #{path}: #{inspect(reason)}")
      end
    end

    :ok
  end
end
