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
    * It can have a password (`Notepad.Backup.Crypt`). It is then written in the
      app's own folder first, and only the encrypted file reaches the USB stick.
      The daily and the pre-restore backups have none: they stay in the app's own
      folder, next to the database they are a copy of.

  Restore first checks the whole file (format, app schema version, row counts and
  checksum), then saves a pre-restore backup of the current data, then replaces
  all data in one transaction. If anything fails, nothing changes. Everyone is
  signed out afterwards.

  Sessions and failed sign-in counters are not backed up. Images and profile
  photos are stored in the file as base64 text. The registration is not in the
  file either: it belongs to this computer, and a restore keeps it when the
  Admin who registered is in the backup (`Notepad.Registration.put_back/1`).

  A backup made by an older version of the app (from data version
  20261216000004, release 0.1.0, on) can still be restored: tables and columns it does not
  have start empty or with their default values.
  """

  import Ecto.Query
  require Logger
  alias Notepad.{Accounts, Audit, Authz, LocalTime, Registration, Repo, UserFiles}
  alias Notepad.Accounts.{LoginAttempt, Photo, Session, User}
  alias Notepad.Audit.Entry
  alias Notepad.Backup.Crypt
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
  # Rows are written back in batches of this many, or of this many bytes when
  # they are large (pictures, long notes), so a restore needs little memory.
  @insert_chunk 200
  @insert_bytes 8_000_000

  # Rows read at a time while a backup is made. Fewer for the tables whose rows
  # can be large: a picture is up to 5 MB.
  @read_rows %{
    "user_photos" => 10,
    "notes" => 50,
    "note_versions" => 20,
    "note_assets" => 2,
    "activity_log" => 100
  }

  # A half-written file older than this was left by a backup that was cut off.
  @leftover_after_s 60 * 60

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

  # Whether the backups in `dir` are the app's own. It opens those itself; every
  # other folder is the person's (`Notepad.UserFiles`). Both sides are expanded:
  # on Windows the data folder is C:\ProgramData/OSNotepad, which Path.expand/1
  # writes as c:/ProgramData/OSNotepad.
  defp own_dir?(dir) do
    Path.expand(dir) in Enum.map([auto_dir(), pre_restore_dir()], &Path.expand/1)
  end

  # For files that are only needed while a backup is made or read.
  defp work_dir, do: Path.join([data_dir(), "backups", "work"])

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

  @doc """
  Deletes what a backup or restore that was cut off (a power cut, the app
  stopped) left in the app's own backup folders. A file still being written is
  newer than an hour, so it stays.
  """
  @spec delete_leftovers() :: :ok
  def delete_leftovers do
    limit = System.os_time(:second) - @leftover_after_s

    for dir <- [auto_dir(), pre_restore_dir(), work_dir()],
        {:ok, names} <- [File.ls(dir)],
        name <- names,
        dir == work_dir() or String.ends_with?(name, ".part"),
        path = Path.join(dir, name),
        {:ok, %{type: :regular, mtime: mtime}} <- [File.stat(path, time: :posix)],
        mtime < limit do
      File.rm(path)
    end

    :ok
  end

  ## Backup

  @doc """
  Writes a backup into `dir` and logs it. `actor` is an Admin, or `:system` for
  the daily automatic backup. With a `password` the file is encrypted. Returns
  the file's path and row counts.
  """
  @spec create(User.t() | :system, String.t(), String.t() | nil) ::
          {:ok, %{path: String.t(), counts: map()}} | {:error, :forbidden | String.t()}
  def create(actor, dir, password \\ nil) do
    with :ok <- authorize(actor, :backup),
         :ok <- check_folder(dir),
         {:ok, result} <- write_backup(dir, password) do
      Audit.log(actor, "backup",
        details: %{
          "file" => Path.basename(result.path),
          "folder" => dir,
          "password" => is_binary(password),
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

  defp check_folder(dir) do
    if is_binary(dir) and own_dir?(dir) and File.dir?(dir),
      do: :ok,
      else: UserFiles.check_folder(dir)
  end

  # The file gets its real name only when it is complete and on the disk.
  defp write_backup(dir, password \\ nil) do
    name = "notepad-backup-#{LocalTime.file_stamp()}#{@extension}"
    save = if own_dir?(dir), do: &UserFiles.save_here/3, else: &UserFiles.save/3

    with {:ok, path, counts} <- save.(dir, name, &write_part(&1, password)) do
      {:ok, %{path: path, counts: counts}}
    end
  rescue
    e ->
      Logger.error("backup failed: " <> Exception.message(e))
      {:error, file_error(error_reason(e))}
  end

  defp write_part(part, nil) do
    counts = write_file(part)
    sync(part)
    _ = File.chmod(part, 0o640)
    {:ok, counts}
  end

  # The readable copy is made in the app's own folder, never on the USB stick.
  defp write_part(part, password) do
    in_work_dir(fn plain ->
      counts = write_file(plain)

      case Crypt.encrypt(plain, part, password) do
        :ok ->
          _ = File.chmod(part, 0o640)
          {:ok, counts}

        {:error, reason} ->
          {:error, file_error(reason)}
      end
    end)
  end

  defp write_file(path) do
    {:ok, counts} =
      File.open!(path, [:write, :binary, :compressed], fn io ->
        Repo.snapshot_transaction(fn -> write_rows(io) end, timeout: :infinity)
      end)

    counts
  end

  # Gives fun a name for a file in the app's own folder, and deletes that file
  # afterwards, whatever happened.
  defp in_work_dir(fun) do
    File.mkdir_p!(work_dir())
    name = Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)
    path = Path.join(work_dir(), name)

    try do
      fun.(path)
    after
      File.rm(path)
    end
  end

  defp error_reason(%File.Error{reason: reason}), do: reason
  defp error_reason(%MatchError{term: {:error, reason}}), do: reason
  defp error_reason(_), do: :unknown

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
        |> Repo.stream(max_rows: Map.get(@read_rows, table, 500))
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

  # `:query_fields` leaves out what is never loaded: the notes' search text, which
  # a restore works out again.
  defp dump(schema, row) do
    Map.new(schema.__schema__(:query_fields), fn field ->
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
  file holds, `:password_needed` for a file with a password when none is given,
  or a message saying why it cannot be restored.
  """
  @spec inspect_file(String.t(), String.t() | nil) ::
          {:ok, info()} | {:error, :password_needed | String.t()}
  def inspect_file(path, password \\ nil) do
    opened(path, password, &check_plain(&1, path))
  end

  defp check_plain(plain, path) do
    case read_file(plain, fn _table, _row, _size, acc -> acc end, nil) do
      {:ok, header, _} -> {:ok, to_info(path, header)}
      {:error, _} = error -> error
    end
  end

  # Calls fun with the path of the readable backup: the file itself, or for a
  # file with a password a copy that lives only as long as fun runs.
  defp opened(path, _password, _fun) when not is_binary(path) or path == "",
    do: {:error, "Choose a backup file first."}

  defp opened(path, password, fun) do
    open = if own_dir?(Path.dirname(path)), do: &UserFiles.open_here/2, else: &UserFiles.open/2

    case open.(path, &readable(&1, password, fun)) do
      {:ok, result} -> result
      {:error, reason} -> {:error, open_error(reason)}
    end
  end

  defp readable(path, password, fun) do
    cond do
      gzip?(path) ->
        fun.(path)

      not Crypt.encrypted?(path) ->
        {:error, "This file is not an OSNotepad backup."}

      password in [nil, ""] ->
        {:error, :password_needed}

      true ->
        in_work_dir(fn plain ->
          case Crypt.decrypt(path, plain, password) do
            :ok -> fun.(plain)
            {:error, reason} -> {:error, open_error(reason)}
          end
        end)
    end
  end

  defp open_error(:wrong_password), do: "That password does not open this backup."
  defp open_error(:damaged), do: "The backup file is incomplete or damaged."
  defp open_error(:enoent), do: "That file does not exist."
  defp open_error(:eacces), do: "You do not have permission to open that file."
  defp open_error(:enospc), do: "This computer's drive is full."
  defp open_error(_reason), do: "That file could not be read."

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

  # Reads and verifies the whole file, calling fun.(table, row, size, acc) for
  # each row; size is the row's length in the file.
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
          acc = fun.(table, row, byte_size(line), acc)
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
  restored, the path of the pre-restore backup, and what became of this
  computer's registration: `:kept`, `:removed` (its Admin is not in the backup)
  or `:none`.
  """
  @spec restore(User.t(), String.t(), String.t() | nil) ::
          {:ok,
           %{
             counts: map(),
             pre_restore_path: String.t(),
             registration: :kept | :removed | :none
           }}
          | {:error, :forbidden | :password_needed | String.t()}
  def restore(actor, path, password \\ nil) do
    with :ok <- authorize(actor, :restore) do
      opened(path, password, &restore_opened(actor, path, &1))
    end
  end

  defp restore_opened(actor, path, plain) do
    with {:ok, info} <- check_plain(plain, path),
         :ok <- File.mkdir_p(pre_restore_dir()) |> folder_result(),
         {:ok, pre} <- write_backup(pre_restore_dir()),
         sign_out = Accounts.prepare_sign_out_everyone(),
         {:ok, registration} <- replace_all(plain) |> restore_result() do
      prune(pre_restore_dir(), keep())
      sign_out.()

      Audit.log(actor, "restore",
        details: %{
          "file" => Path.basename(path),
          "counts" => info.counts,
          "pre_restore_backup" => Path.basename(pre.path)
        }
      )

      registration = Registration.after_restore(actor, registration)
      {:ok, %{counts: info.counts, pre_restore_path: pre.path, registration: registration}}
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
    # A row could not be written (see insert_row_or_throw/4): the file was fine.
    {:restore_insert_failed, e} ->
      Logger.error("restore failed: " <> Exception.message(e))
      {:error, "The restore failed and nothing was changed."}
  end

  defp do_replace_all(path) do
    Repo.transaction(
      fn ->
        registration = Registration.take_out()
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
        case read_file(path, &insert_row_or_throw/4, %{}) do
          {:ok, _header, pending} ->
            flush_all(pending)
            Repo.reset_sequences(Enum.map(@tables, &elem(&1, 0)))
            Registration.put_back(registration)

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
  defp insert_row_or_throw(table, row, size, pending) do
    buffer_row(table, row, size, pending)
  rescue
    e -> throw({:restore_insert_failed, e})
  end

  # Rows arrive table by table (users, notes, log). Before the first row of a
  # table is buffered, the rows still held for earlier tables are written, so
  # parents (users) are always in the database before their children (notes).
  defp buffer_row(table, row, size, pending) do
    pending =
      if Map.has_key?(pending, table), do: pending, else: flush_all(pending)

    {rows, bytes} = Map.get(pending, table, {[], 0})
    {rows, bytes} = {[row | rows], bytes + size}

    if length(rows) >= @insert_chunk or bytes >= @insert_bytes do
      insert_rows(table, rows)
      Map.put(pending, table, {[], 0})
    else
      Map.put(pending, table, {rows, bytes})
    end
  end

  # Writes every buffered row, parents first, and returns the emptied buffer.
  defp flush_all(pending) do
    for {table, _} <- @tables, {[_ | _] = rows, _bytes} <- [pending[table]] do
      insert_rows(table, rows)
    end

    Map.new(pending, fn {table, _buffer} -> {table, {[], 0}} end)
  end

  defp insert_rows(table, rows) do
    {_, schema} = List.keyfind(@tables, table, 0)
    entries = rows |> Enum.reverse() |> Enum.map(&load(schema, &1))
    Repo.insert_all(schema, entries)
  end

  defp load(Note, row) do
    fields = load_fields(Note, row)
    [{:search_text, Note.search_text(fields[:title], fields[:body])} | fields]
  end

  defp load(schema, row), do: load_fields(schema, row)

  # A column missing from the row (a backup from an older version) gets the
  # schema's default.
  defp load_fields(schema, row) do
    defaults = schema.__struct__()

    for field <- schema.__schema__(:query_fields) do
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
