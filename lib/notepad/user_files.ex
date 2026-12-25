defmodule Notepad.UserFiles do
  @moduledoc """
  The person's own folders: where a backup or an export is saved, and where a
  backup is read from. Everything the app writes to or reads from a path that the
  person chose goes through here.

  On Linux and macOS the backend runs as the signed-in person, so it does this
  itself.

  On Windows it runs in the OSNotepad service, whose account can open the data
  folder but no person's folders. The window runs as the person, so the backend
  asks the window (`Notepad.UserFiles.Window`, src-tauri/src/files.rs) and hands
  files over in a private folder that the service makes for this one window
  (src-tauri/service/src/backend.rs):

    * `out`: the backend writes a file here, and the window copies it to the
      folder the person chose;
    * `in`: the backend makes an empty file here, and the window copies the
      chosen backup into it.
  """

  alias Notepad.UserFiles.Window

  @doc "Whether the window opens the person's folders (Windows)."
  @spec window?() :: boolean()
  def window?, do: handover_dir() != nil

  defp handover_dir, do: Application.get_env(:notepad, :handover_dir)

  @doc "Is `folder` a folder that is there now? The message says what to do if not."
  @spec check_folder(term()) :: :ok | {:error, String.t()}
  def check_folder(folder) do
    cond do
      not absolute?(folder) -> {:error, "Choose a folder first."}
      folder_there?(folder) -> :ok
      true -> {:error, "That folder does not exist. Is the USB drive plugged in?"}
    end
  end

  defp folder_there?(folder) do
    if window?(),
      do: Window.ask(%{do: "check", folder: folder}) == {:ok, nil},
      else: File.dir?(folder)
  end

  defp absolute?(path), do: is_binary(path) and Path.type(path) == :absolute

  @doc """
  Saves a new file called `name` in `folder`. `fun` gets the path to write to and
  returns `{:ok, value}`, or an error, which is returned as it is.

  The file gets its name only when it is complete, and never replaces another
  one: `Rent (2).pdf` is used when there is a `Rent.pdf`. Returns the file's path.
  Raises `File.Error` when it cannot be saved.
  """
  @spec save(String.t(), String.t(), (String.t() -> {:ok, value} | error)) ::
          {:ok, String.t(), value} | error
        when value: term(), error: {:error, term()}
  def save(folder, name, fun) do
    if window?(), do: save_by_window(folder, name, fun), else: save_here(folder, name, fun)
  end

  @doc "As `save/3`, for a folder of the app itself, which the window cannot open."
  @spec save_here(String.t(), String.t(), (String.t() -> {:ok, value} | error)) ::
          {:ok, String.t(), value} | error
        when value: term(), error: {:error, term()}
  def save_here(folder, name, fun) do
    path = unique_path(Path.join(folder, name))
    part = path <> ".part"

    try do
      with {:ok, value} <- fun.(part) do
        File.rename!(part, path)
        {:ok, path, value}
      end
    after
      File.rm(part)
    end
  end

  defp save_by_window(folder, name, fun) do
    file = handover_file("out")

    try do
      with {:ok, value} <- fun.(file) do
        case Window.ask(%{do: "save", from: file, folder: folder, name: name}, :infinity) do
          {:ok, name} when is_binary(name) ->
            {:ok, Path.join(folder, name), value}

          {:error, reason} ->
            raise File.Error, reason: reason, action: "save a file in", path: folder
        end
      end
    after
      File.rm(file)
    end
  end

  @doc """
  Calls `fun` with a path where the file `path` can be read, and returns
  `{:ok, result}`. That path is only good while `fun` runs.
  """
  @spec open(String.t(), (String.t() -> result)) :: {:ok, result} | {:error, File.posix()}
        when result: term()
  def open(path, fun) do
    cond do
      not absolute?(path) -> {:error, :enoent}
      window?() -> open_by_window(path, fun)
      true -> open_here(path, fun)
    end
  end

  @doc "As `open/2`, for a file of the app itself, which the window cannot open."
  @spec open_here(String.t(), (String.t() -> result)) :: {:ok, result} | {:error, File.posix()}
        when result: term()
  def open_here(path, fun) do
    if File.regular?(path), do: {:ok, fun.(path)}, else: {:error, :enoent}
  end

  defp open_by_window(path, fun) do
    file = handover_file("in")

    try do
      with :ok <- File.write(file, "", [:exclusive]),
           {:ok, _} <- Window.ask(%{do: "open", path: path, to: file}, :infinity) do
        {:ok, fun.(file)}
      end
    after
      File.rm(file)
    end
  end

  defp handover_file(folder) do
    name = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
    Path.join([handover_dir(), folder, name])
  end

  @doc """
  The person's home folder and drives as the window sees them, or `:here` when the
  backend can look itself (`Notepad.Drives`).
  """
  @spec places() ::
          :here | %{home: String.t() | nil, drives: [%{name: String.t(), path: String.t()}]}
  def places do
    if window?() do
      case Window.ask(%{do: "places"}) do
        {:ok, %{"home" => home, "drives" => drives}} ->
          %{home: home, drives: for(d <- drives, do: %{name: d["name"], path: d["path"]})}

        {:error, _} ->
          %{home: nil, drives: []}
      end
    else
      :here
    end
  end

  @doc "`path`, or `name (2).ext` and so on when a file of that name is already there."
  @spec unique_path(String.t()) :: String.t()
  def unique_path(path), do: unique_path(path, 1)

  defp unique_path(path, n) do
    candidate =
      if n == 1 do
        path
      else
        ext = Path.extname(path)
        Path.rootname(path) <> " (#{n})" <> ext
      end

    if File.exists?(candidate) or File.exists?(candidate <> ".part"),
      do: unique_path(path, n + 1),
      else: candidate
  end
end
