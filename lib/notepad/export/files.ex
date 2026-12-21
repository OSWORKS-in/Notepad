defmodule Notepad.Export.Files do
  @moduledoc false
  # File names for exports, and the .zip that holds one file per note.

  @max_name 80

  @doc """
  The file name for one note: its ID, then its title, made safe for Windows,
  macOS and Linux. Letters in any script are kept.

      iex> Notepad.Export.Files.note_name(12, "Rent: Dec/Jan?", "pdf")
      "12 - Rent Dec-Jan.pdf"
      iex> Notepad.Export.Files.note_name(3, "  ", "csv")
      "3 - Untitled note.csv"
  """
  @spec note_name(integer(), String.t() | nil, String.t()) :: String.t()
  def note_name(id, title, ext), do: "#{id} - #{safe_title(title)}.#{ext}"

  defp safe_title(title) do
    name =
      (title || "")
      |> String.replace(~r/[\/\\|]/u, "-")
      |> String.replace(~r/[:*?"<>]/u, "")
      |> String.replace(~r/[\p{Cc}\x{202A}-\x{202E}\x{2066}-\x{2069}]/u, " ")
      |> String.replace(~r/\s+/u, " ")
      |> String.slice(0, @max_name)
      |> String.trim()
      |> String.trim_trailing(".")
      |> String.trim_trailing("-")
      |> String.trim()

    if name == "", do: "Untitled note", else: name
  end

  @doc "The file name for several notes in one file."
  @spec bulk_name(String.t(), String.t()) :: String.t()
  def bulk_name(stamp, ext), do: "notepad-notes-#{stamp}.#{ext}"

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

  @doc "Zips the files `names` from folder `dir` into `path`."
  @spec zip(String.t(), String.t(), [String.t()]) :: :ok | {:error, term()}
  def zip(path, dir, names) do
    case :zip.create(
           String.to_charlist(path),
           Enum.map(names, &String.to_charlist/1),
           cwd: String.to_charlist(dir)
         ) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "A new private folder for an export's working files."
  @spec temp_dir() :: String.t()
  def temp_dir do
    dir = Path.join(System.tmp_dir!(), "notepad-export-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    File.chmod(dir, 0o700)
    dir
  end
end
