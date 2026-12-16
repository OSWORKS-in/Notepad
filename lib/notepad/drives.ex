defmodule Notepad.Drives do
  @moduledoc """
  Finds plugged-in USB drives and other removable media, so the backup and
  export screens can offer them with one click (FR-15).

  On Debian with Xfce, removable media are mounted under `/media/<user>/` (or
  `/run/media/<user>/` on some systems). The backend runs with the signed-in
  OS user's real user id, so that user's name is found from `/proc/self/status`
  and `/etc/passwd`. Returns `[]` on systems without these files.
  """

  @doc "Lists mounted removable drives as `%{name: label, path: absolute_path}`."
  @spec list() :: [%{name: String.t(), path: String.t()}]
  def list do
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

  @doc "The name of the OS user running the app (real user id), or nil."
  @spec os_user() :: String.t() | nil
  def os_user do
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
  the backend's own HOME is the data folder, so it is looked up here.
  """
  @spec home() :: String.t() | nil
  def home do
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
