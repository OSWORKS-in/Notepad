defmodule Notepad.Export.Files do
  @moduledoc false
  # File names for exports, and the .zip that holds one file per note.

  # A file name can hold 255 bytes, and a letter can take 3 or more of them.
  # This leaves room for the note's ID, " (2)", the extension and ".part".
  @max_name 80
  @max_name_bytes 200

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
      |> cut(@max_name_bytes)
      |> String.trim()
      |> String.trim_trailing(".")
      |> String.trim_trailing("-")
      |> String.trim()

    if name == "", do: "Untitled note", else: name
  end

  # The longest start of `text` that fits in `max` bytes, in whole letters.
  defp cut(text, max) when byte_size(text) <= max, do: text

  defp cut(text, max) do
    text
    |> String.graphemes()
    |> Enum.reduce_while("", fn letter, name ->
      if byte_size(name) + byte_size(letter) > max,
        do: {:halt, name},
        else: {:cont, name <> letter}
    end)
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

  @doc """
  A new private folder for the working files of an export or import. The caller
  deletes it. Uninstalling deletes any left by a crash, by the start of the name
  (packaging/postrm, packaging/windows/hooks.nsh, packaging/osnotepad).
  """
  @spec temp_dir() :: String.t()
  def temp_dir do
    # Random, because every user of the computer shares /tmp on Linux.
    suffix = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    dir = Path.join(System.tmp_dir!(), "OSNotepad-export-#{suffix}")
    File.mkdir!(dir)
    File.chmod(dir, 0o700)
    dir
  end
end
