defmodule Notepad.Backup do
  @moduledoc """
  Backup and restore (FR-15 to FR-17).

  A backup is one file, `notepad-backup-YYYY-MM-DD_HHMMSS.npbak`: gzip-compressed
  text with a header line, one JSON line per row, and a SHA-256 checksum line.

    * It is written from one consistent snapshot, so the app can stay in use while
      it runs (`Notepad.Repo.snapshot_transaction/1`).
    * It is written to a temporary name, flushed to disk, then renamed, so a
      pulled USB stick never leaves a half-written file under the real name.
    * It holds rows, not a copy of the database file, so the same file can be
      restored on SQLite or PostgreSQL (NFR-13).

  Restore first checks the whole file (format, app schema version, row counts and
  checksum), then saves a pre-restore backup of the current data, then replaces
  all data in one transaction. If anything fails, nothing changes. Everyone is
  signed out afterwards.

  Sessions and failed sign-in counters are not backed up. Images and profile
  photos are stored in the file as base64 text.

  A backup made by an older version of the app (from data version
  20261216000004, release 0.1.0, on) can still be restored: tables and columns it does not
  have start empty or with their default values.
  """

  import Ecto.Query
  require Logger
  alias Notepad.{Accounts, Audit, Authz, LocalTime, Repo}
  alias Notepad.Accounts.{LoginAttempt, Photo, Session, User}
  alias Notepad.Audit.Entry
  alias Notepad.Notes.{Asset, Mark, Note, Version}

  # The first line of every backup file. Unchanged since the first release,
  # so older backups still restore.
  @magic "notepad-poc-backup"
  @format_version 1
  @extension ".npbak"
  # Parents before children: rows are restored in this order.
  @tables [
    {"users", User},
    {"user_photos", Photo},
    {"notes", Note},
    {"note_versions", Version},
    {"note_marks", Mark},
    {"note_assets", Asset},
    {"activity_log", Entry}
  ]
  # The oldest data version whose backups can still be restored (release 0.1.0).
  @oldest_readable 20_261_216_000_004
  @insert_chunk 200

  @type info :: %{
          path: String.t(),
          created_at: String.t(),
          app_version: String.t(),
          schema_version: integer(),
          counts: %{String.t() => non_neg_integer()}
        }

  ## Folders

  @doc "Folder for the daily automatic backups."
  @spec auto_dir() :: String.t()
  def auto_dir, do: Path.join([data_dir(), "backups", "auto"])

  @doc "Folder for the copies saved before each restore."
  @spec pre_restore_dir() :: String.t()
  def pre_restore_dir, do: Path.join([data_dir(), "backups", "pre-restore"])

  defp data_dir, do: Application.fetch_env!(:notepad, :data_dir)

  @doc "Lists backup files in a folder, newest first."
  @spec list_backups(String.t()) :: [
          %{name: String.t(), path: String.t(), size: integer(), modified: DateTime.t()}
        ]
  def list_backups(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        for name <- names,
            String.ends_with?(name, @extension),
            path = Path.join(dir, name),
            {:ok, stat} <- [File.stat(path, time: :posix)] do
          %{name: name, path: path, size: stat.size, modified: DateTime.from_unix!(stat.mtime)}
        end
        |> Enum.sort_by(&sort_key(&1.name), :desc)

      {:error, _} ->
        []
    end
  end

  # Sort by the date in the name, not the whole name: files made before the
  # rename are called notepad-poc-backup-…, and "poc" would sort them after
  # newer notepad-backup-… files, so pruning would delete the new ones first.
  # Files without a date sort as the oldest.
  defp sort_key(name) do
    case Regex.run(~r/\d{4}-\d{2}-\d{2}_\d{6}/, name) do
      [stamp] -> {stamp, name}
      nil -> {"", name}
    end
  end

  @doc "Deletes all but the newest `keep` backups in a folder."
  @spec prune(String.t(), pos_integer()) :: :ok
  def prune(dir, keep) do
    dir |> list_backups() |> Enum.drop(keep) |> Enum.each(&File.rm(&1.path))
  end

  ## Backup

  @doc """
  Writes a backup into `dir` and logs it. `actor` is an Admin, or `:system` for
  the daily automatic backup. Returns the file's path and row counts.
  """
  @spec create(User.t() | :system, String.t()) ::
          {:ok, %{path: String.t(), counts: map()}} | {:error, :forbidden | String.t()}
  def create(actor, dir) do
    with :ok <- authorize(actor, :backup),
         :ok <- check_folder(dir),
         {:ok, result} <- write_backup(dir) do
      Audit.log(actor, "backup",
        details: %{
          "file" => Path.basename(result.path),
          "folder" => dir,
          "counts" => result.counts
        }
      )

      {:ok, result}
    end
  end

  @doc "How many rows a backup made now would hold, per table. Admins only."
  @spec current_counts(User.t()) :: {:ok, map()} | {:error, :forbidden}
  def current_counts(actor) do
    with :ok <- authorize(actor, :backup), do: {:ok, table_counts()}
  end

  defp table_counts,
    do: Map.new(@tables, fn {table, schema} -> {table, Repo.aggregate(schema, :count)} end)

  defp authorize(:system, _action), do: :ok
  defp authorize(actor, action), do: Authz.authorize(actor, action)

  @doc false
  def check_folder(dir) do
    cond do
      not is_binary(dir) or dir == "" -> {:error, "Choose a folder first."}
      Path.type(dir) != :absolute -> {:error, "Choose a folder first."}
      not File.dir?(dir) -> {:error, "That folder does not exist. Is the USB drive plugged in?"}
      true -> :ok
    end
  end

  defp write_backup(dir) do
    path = Path.join(dir, "notepad-backup-#{LocalTime.file_stamp()}#{@extension}")
    path = unique_path(path)
    tmp = path <> ".part"

    try do
      {:ok, counts} =
        File.open!(tmp, [:write, :binary, :compressed], fn io ->
          Repo.snapshot_transaction(fn -> write_rows(io) end, timeout: :infinity)
        end)

      sync(tmp)
      File.rename!(tmp, path)
      _ = File.chmod(path, 0o640)
      {:ok, %{path: path, counts: counts}}
    rescue
      e ->
        File.rm(tmp)
        Logger.error("backup failed: " <> Exception.message(e))
        {:error, file_error(error_reason(e))}
    end
  end

  defp error_reason(%File.Error{reason: reason}), do: reason
  defp error_reason(%MatchError{term: {:error, reason}}), do: reason
  defp error_reason(_), do: :unknown

  defp unique_path(path) do
    if File.exists?(path) do
      unique_path(String.replace_suffix(path, @extension, "-1" <> @extension))
    else
      path
    end
  end

  defp write_rows(io) do
    counts = table_counts()

    header = %{
      "format" => @magic,
      "format_version" => @format_version,
      "app_version" => app_version(),
      "schema_version" => schema_version(),
      "database" => to_string(Repo.kind()),
      "created_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "counts" => counts
    }

    hash = write_line(io, :crypto.hash_init(:sha256), Jason.encode!(header))

    hash =
      Enum.reduce(@tables, hash, fn {table, schema}, hash ->
        from(r in schema, order_by: r.id)
        |> Repo.stream(max_rows: 500)
        |> Enum.reduce(hash, fn row, hash ->
          write_line(io, hash, Jason.encode!(%{"t" => table, "r" => dump(schema, row)}))
        end)
      end)

    checksum = hash |> :crypto.hash_final() |> Base.encode16(case: :lower)
    :ok = IO.binwrite(io, Jason.encode!(%{"sha256" => checksum}) <> "\n")
    counts
  end

  defp write_line(io, hash, json) do
    line = json <> "\n"
    :ok = IO.binwrite(io, line)
    :crypto.hash_update(hash, line)
  end

  defp dump(schema, row) do
    Map.new(schema.__schema__(:fields), fn field ->
      value = Map.fetch!(row, field)

      value =
        if schema.__schema__(:type, field) == :binary and is_binary(value),
          do: Base.encode64(value),
          else: value

      {to_string(field), value}
    end)
  end

  # Flush to the disk (or USB stick) before the file gets its real name.
  # Windows flushes only a file opened for writing; with :read as well, opening
  # it does not empty it.
  defp sync(path) do
    {:ok, fd} = :file.open(path, [:read, :write, :raw])
    :ok = :file.sync(fd)
    :file.close(fd)
  end

  ## Checking a file

  @doc """
  Checks a backup file completely without changing anything. Returns what the
  file holds, or a message saying why it cannot be restored.
  """
  @spec inspect_file(String.t()) :: {:ok, info()} | {:error, String.t()}
  def inspect_file(path) do
    with :ok <- check_file(path) do
      read_file(path, fn _table, _row, acc -> acc end, nil)
      |> case do
        {:ok, header, _} -> {:ok, to_info(path, header)}
        {:error, _} = error -> error
      end
    end
  end

  defp check_file(path) do
    cond do
      not is_binary(path) or path == "" -> {:error, "Choose a backup file first."}
      not File.regular?(path) -> {:error, "That file does not exist."}
      not gzip?(path) -> {:error, "This file is not an OSNotepad backup."}
      true -> :ok
    end
  end

  # Every backup is gzip; checking the first two bytes rejects other files cheaply.
  defp gzip?(path) do
    case File.open(path, [:read, :binary], &IO.binread(&1, 2)) do
      {:ok, <<0x1F, 0x8B>>} -> true
      _ -> false
    end
  end

  defp to_info(path, header) do
    %{
      path: path,
      created_at: header["created_at"],
      app_version: header["app_version"],
      schema_version: header["schema_version"],
      counts: header["counts"]
    }
  end

  # Reads and verifies the whole file, calling fun.(table, row, acc) for each row.
  # The result only counts if the checksum and row counts match at the end.
  defp read_file(path, fun, acc) do
    path
    |> File.stream!([:compressed])
    |> Enum.reduce_while({:start, nil, :crypto.hash_init(:sha256), %{}, acc}, fn line, state ->
      read_line(line, state, fun)
    end)
    |> case do
      {:end, header, counts, acc} ->
        if counts == Map.merge(zero_counts(), header["counts"]) do
          {:ok, header, acc}
        else
          {:error, "The backup file is incomplete or damaged (row counts do not match)."}
        end

      {:error, _} = error ->
        error

      _ ->
        {:error, "The backup file is incomplete: it ends before its checksum."}
    end
  rescue
    e ->
      Logger.warning("backup file rejected: " <> Exception.message(e))
      {:error, "This file is damaged or is not an OSNotepad backup."}
  end

  defp zero_counts, do: Map.new(@tables, fn {table, _} -> {table, 0} end)

  defp read_line(line, {:start, nil, hash, counts, acc}, _fun) do
    with {:ok, %{"format" => @magic} = header} <- Jason.decode(line),
         :ok <- check_header(header) do
      {:cont, {:rows, header, :crypto.hash_update(hash, line), counts, acc}}
    else
      {:error, message} when is_binary(message) -> {:halt, {:error, message}}
      _ -> {:halt, {:error, "This file is not an OSNotepad backup."}}
    end
  end

  defp read_line(line, {:rows, header, hash, counts, acc}, fun) do
    case Jason.decode!(line) do
      %{"t" => table, "r" => row} when is_map(row) ->
        if List.keymember?(@tables, table, 0) do
          acc = fun.(table, row, acc)
          counts = Map.update(counts, table, 1, &(&1 + 1))
          {:cont, {:rows, header, :crypto.hash_update(hash, line), counts, acc}}
        else
          {:halt, {:error, "This backup contains data this version does not understand."}}
        end

      %{"sha256" => expected} ->
        actual = hash |> :crypto.hash_final() |> Base.encode16(case: :lower)

        if Plug.Crypto.secure_compare(actual, expected) do
          {:cont, {:end, header, Map.merge(zero_counts(), counts), acc}}
        else
          {:halt, {:error, "The backup file is damaged (checksum does not match)."}}
        end
    end
  end

  defp read_line(_line, {:end, _header, _counts, _acc}, _fun) do
    {:halt, {:error, "The backup file has extra data after its checksum."}}
  end

  defp check_header(%{
         "format_version" => @format_version,
         "schema_version" => version,
         "counts" => counts
       })
       when is_map(counts) do
    current = schema_version()

    cond do
      not is_integer(version) ->
        {:error, "This file is not an OSNotepad backup."}

      version > current ->
        {:error,
         "This backup was made by a newer version of OSNotepad (data version #{version}, " <>
           "this app uses #{current}). Update OSNotepad first."}

      version < @oldest_readable ->
        {:error,
         "This backup was made by a version of OSNotepad too old to restore " <>
           "(data version #{version})."}

      true ->
        :ok
    end
  end

  defp check_header(_), do: {:error, "This backup was made by a newer version of OSNotepad."}

  ## Restore

  @doc """
  Replaces all data with the contents of a backup file (FR-17).

  The file is checked first; then a pre-restore backup of the current data is
  saved; then everything is replaced in one transaction. Returns the counts
  restored and the path of the pre-restore backup.
  """
  @spec restore(User.t(), String.t()) ::
          {:ok, %{counts: map(), pre_restore_path: String.t()}}
          | {:error, :forbidden | String.t()}
  def restore(actor, path) do
    with :ok <- authorize(actor, :restore),
         {:ok, info} <- inspect_file(path),
         :ok <- File.mkdir_p(pre_restore_dir()) |> folder_result(),
         {:ok, pre} <- write_backup(pre_restore_dir()),
         sign_out = Accounts.prepare_sign_out_everyone(),
         {:ok, _} <- replace_all(path) |> restore_result() do
      prune(pre_restore_dir(), keep())
      sign_out.()

      Audit.log(actor, "restore",
        details: %{
          "file" => Path.basename(path),
          "counts" => info.counts,
          "pre_restore_backup" => Path.basename(pre.path)
        }
      )

      {:ok, %{counts: info.counts, pre_restore_path: pre.path}}
    end
  end

  defp restore_result({:ok, _} = ok), do: ok
  defp restore_result({:error, message}) when is_binary(message), do: {:error, message}

  defp folder_result(:ok), do: :ok
  defp folder_result({:error, reason}), do: {:error, file_error(reason)}

  defp replace_all(path) do
    do_replace_all(path)
  rescue
    e ->
      Logger.error("restore failed: " <> Exception.message(e))
      {:error, "The restore failed and nothing was changed."}
  catch
    # A row could not be written (see insert_row_or_throw/3): the file was fine.
    {:restore_insert_failed, e} ->
      Logger.error("restore failed: " <> Exception.message(e))
      {:error, "The restore failed and nothing was changed."}
  end

  defp do_replace_all(path) do
    Repo.transaction(
      fn ->
        Repo.delete_all(Session)
        Repo.delete_all(LoginAttempt)
        Repo.delete_all(Entry)
        Repo.delete_all(Asset)
        Repo.delete_all(Mark)
        Repo.delete_all(Version)
        Repo.delete_all(Note)
        Repo.delete_all(Photo)
        Repo.delete_all(User)

        # The file is checked again while it is read, in case it changed since the
        # first check; any problem rolls everything back.
        case read_file(path, &insert_row_or_throw/3, %{}) do
          {:ok, _header, pending} ->
            flush_all(pending)
            Repo.reset_sequences(Enum.map(@tables, &elem(&1, 0)))

          {:error, message} ->
            Repo.rollback(message)
        end
      end,
      timeout: :infinity
    )
  end

  # read_file/3 reports anything raised while reading as a damaged file. A row
  # that cannot be written is a different failure, so it leaves as a throw, which
  # read_file's rescue does not catch; the transaction still rolls back.
  defp insert_row_or_throw(table, row, pending) do
    buffer_row(table, row, pending)
  rescue
    e -> throw({:restore_insert_failed, e})
  end

  # Rows arrive table by table (users, notes, log). Before the first row of a
  # table is buffered, the rows still held for earlier tables are written, so
  # parents (users) are always in the database before their children (notes).
  defp buffer_row(table, row, pending) do
    pending =
      if Map.has_key?(pending, table), do: pending, else: flush_all(pending)

    pending = Map.update(pending, table, [row], &[row | &1])

    if length(pending[table]) >= @insert_chunk do
      insert_rows(table, pending[table])
      Map.put(pending, table, [])
    else
      pending
    end
  end

  # Writes every buffered row, parents first, and returns the emptied buffer.
  defp flush_all(pending) do
    for {table, _} <- @tables, rows = Map.get(pending, table, []), rows != [] do
      insert_rows(table, rows)
    end

    Map.new(pending, fn {table, _rows} -> {table, []} end)
  end

  defp insert_rows(table, rows) do
    {_, schema} = List.keyfind(@tables, table, 0)
    entries = rows |> Enum.reverse() |> Enum.map(&load(schema, &1))
    Repo.insert_all(schema, entries)
  end

  # A column missing from the row (a backup from an older version) gets the
  # schema's default.
  defp load(schema, row) do
    defaults = schema.__struct__()

    for field <- schema.__schema__(:fields) do
      type = schema.__schema__(:type, field)

      raw =
        case Map.fetch(row, to_string(field)) do
          {:ok, value} when type == :binary and is_binary(value) -> Base.decode64!(value)
          {:ok, value} -> value
          :error -> Map.get(defaults, field)
        end

      case Ecto.Type.cast(type, raw) do
        {:ok, value} -> {field, value}
        _ -> raise ArgumentError, "bad value for #{field}"
      end
    end
  end

  ## Helpers

  @doc "The current data (schema) version: the newest migration applied."
  @spec schema_version() :: integer()
  def schema_version do
    Repo.one(from(m in "schema_migrations", select: max(m.version))) || 0
  end

  defp app_version, do: :notepad |> Application.spec(:vsn) |> to_string()

  defp keep, do: Application.fetch_env!(:notepad, :auto_backup_keep)

  defp file_error(:eacces), do: "You do not have permission to write to that folder."
  defp file_error(:erofs), do: "That drive is read-only."
  defp file_error(:enospc), do: "The drive is full."
  defp file_error(:enoent), do: "That folder does not exist. Is the USB drive plugged in?"
  defp file_error(:unknown), do: "The backup could not be written."
  defp file_error(reason), do: "The backup could not be written (#{:file.format_error(reason)})."
end
