defmodule Notepad.Drives do
  @moduledoc """
  Finds plugged-in USB drives and other removable media, so the backup and
  export screens can offer them with one click (FR-15).

  On Debian with Xfce, removable media are mounted under `/media/<user>/` (or
  `/run/media/<user>/` on some systems). The backend runs with the signed-in
  OS user's real user id, so that user's name is found from `/proc/self/status`
  and `/etc/passwd`. Returns `[]` on systems without these files.

  On Windows, every drive letter from D: to Z: that is ready is offered (not the
  system drive): USB sticks, SD cards and second disks. The installed app asks the
  window for them, because the OSNotepad service does not see the person's own
  network drives (`Notepad.UserFiles`).

  On macOS, every volume mounted under `/Volumes` is offered, except the
  startup disk (a link to `/` there) and the system's hidden volumes.
  """

  alias Notepad.UserFiles

  @doc "Lists mounted removable drives as `%{name: label, path: absolute_path}`."
  @spec list() :: [%{name: String.t(), path: String.t()}]
  def list do
    case UserFiles.places() do
      :here -> list_here()
      %{drives: drives} -> drives
    end
  end

  defp list_here do
    case os() do
      :windows -> windows_drives(System.get_env("SystemDrive", "C:"), &File.dir?/1)
      :macos -> mac_volumes("/Volumes")
      :linux -> unix_drives()
    end
  end

  @doc false
  # Drive letters D: to Z: for which `ready?` holds, except the system drive.
  # Pure apart from `ready?`, so it can be tested on any OS.
  @spec windows_drives(String.t(), (String.t() -> boolean())) :: [
          %{name: String.t(), path: String.t()}
        ]
  def windows_drives(system_drive, ready?) do
    system = system_drive |> String.trim() |> String.slice(0, 2) |> String.upcase()

    for letter <- ?D..?Z,
        name = <<letter, ?:>>,
        name != system,
        path = name <> "/",
        ready?.(path) do
      %{name: name, path: path}
    end
  end

  @doc false
  # The volumes in `base` (macOS: /Volumes) that are real folders: the startup
  # disk is a link to `/` there, and names starting with "." or "com.apple."
  # are the system's own (Time Machine snapshots and the like).
  @spec mac_volumes(Path.t()) :: [%{name: String.t(), path: String.t()}]
  def mac_volumes(base) do
    case File.ls(base) do
      {:ok, entries} ->
        for entry <- Enum.sort(entries),
            not String.starts_with?(entry, [".", "com.apple."]),
            path = Path.join(base, entry),
            match?({:ok, %File.Stat{type: :directory}}, File.lstat(path)) do
          %{name: entry, path: path}
        end

      {:error, _} ->
        []
    end
  end

  @doc """
  An example backup file path for this OS, shown greyed in the file field.
  """
  @spec example_path() :: String.t()
  def example_path do
    case os() do
      :windows -> "E:/notepad-backup-….npbak"
      :macos -> "/Volumes/…/notepad-backup-….npbak"
      :linux -> "/media/…/notepad-backup-….npbak"
    end
  end

  defp os do
    case :os.type() do
      {:win32, _} -> :windows
      {:unix, :darwin} -> :macos
      _ -> :linux
    end
  end

  defp unix_drives do
    case os_user() do
      nil ->
        []

      user ->
        for base <- ["/media/#{user}", "/run/media/#{user}"],
            {:ok, entries} <- [File.ls(base)],
            entry <- Enum.sort(entries),
            path = Path.join(base, entry),
            File.dir?(path) do
          %{name: entry, path: path}
        end
    end
  end

  @doc """
  The name of the OS user at the window, or nil. On Windows and macOS the program
  that starts the backend finds it out from the system and passes it on
  (src-tauri/service, src-tauri/helper); without one, as in development, it is in
  the environment. On Linux it belongs to the backend's own user id.
  """
  @spec os_user() :: String.t() | nil
  def os_user do
    case os() do
      :windows -> System.get_env("NOTEPAD_OS_USER") || System.get_env("USERNAME")
      :macos -> System.get_env("NOTEPAD_OS_USER") || System.get_env("USER")
      :linux -> unix_user()
    end
  end

  defp unix_user do
    with {:ok, status} <- File.read("/proc/self/status"),
         [_, uid] <- Regex.run(~r/^Uid:\s+(\d+)/m, status),
         {:ok, passwd} <- File.read("/etc/passwd") do
      passwd
      |> String.split("\n")
      |> Enum.find_value(fn line ->
        case String.split(line, ":") do
          [name, _, ^uid | _] -> name
          _ -> nil
        end
      end)
    else
      _ -> nil
    end
  end

  @doc """
  The OS user's home folder, or nil. A starting point for the folder field;
  the backend's own HOME is not the person's, so it is looked up here.
  """
  @spec home() :: String.t() | nil
  def home do
    case UserFiles.places() do
      :here -> home_here()
      %{home: home} -> home
    end
  end

  defp home_here do
    case os() do
      :windows -> env_dir("USERPROFILE")
      :macos -> env_dir("NOTEPAD_USER_HOME") || env_dir("HOME")
      :linux -> unix_home()
    end
  end

  defp env_dir(name) do
    case System.get_env(name) do
      dir when is_binary(dir) and dir != "" -> if File.dir?(dir), do: dir
      _ -> nil
    end
  end

  defp unix_home do
    with user when is_binary(user) <- os_user(),
         {:ok, passwd} <- File.read("/etc/passwd"),
         line when is_binary(line) <-
           passwd |> String.split("\n") |> Enum.find(&String.starts_with?(&1, user <> ":")),
         [_, _, _, _, _, dir | _] <- String.split(line, ":"),
         true <- File.dir?(dir) do
      dir
    else
      _ -> nil
    end
  end
end
