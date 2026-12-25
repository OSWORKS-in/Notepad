defmodule Notepad.Import do
  @moduledoc """
  Imports one file (PDF, Word, Excel or CSV) as one new note.

  A file OSNotepad exported carries the note itself, and gives it back as it
  was: title, amount, formatting and pictures. Any other file is converted:
  its headings, paragraphs, lists, tables and pictures become the note's.
  What a file holds is checked from its first bytes, not from its name, and
  everything read from it goes through the same checks as typed text.
  """

  alias Notepad.{Money, Notes}
  alias Notepad.Export.{Files, Restore}
  alias Notepad.Import.{Csv, Doc, Excel, Pdf, Word, Zip}
  alias Notepad.Notes.Content

  @max_bytes 20_000_000
  @formats %{".pdf" => :pdf, ".docx" => :docx, ".xlsx" => :xlsx, ".csv" => :csv}

  @doc "The largest file that can be imported, in bytes."
  @spec max_bytes() :: pos_integer()
  def max_bytes, do: @max_bytes

  @doc "The file name endings that can be imported."
  @spec extensions() :: [String.t()]
  def extensions, do: Map.keys(@formats)

  @doc """
  Imports the file at `path`, uploaded as `name`. Returns the new note and
  whether the file held more than a note can, so only its first part was
  imported.
  """
  @spec import_file(Notepad.Accounts.User.t(), %{path: String.t(), name: String.t()}) ::
          {:ok, Notes.Note.t(), boolean()} | {:error, String.t()}
  def import_file(actor, %{path: path, name: name}) do
    with {:ok, format} <- format(name),
         {:ok, bin} <- read(path),
         :ok <- check_kind(format, bin),
         {:ok, attrs, images, cut?} <- format |> convert(bin, path, name) |> attrs(name),
         {:ok, saved} <- save(actor, attrs, images, name, format) do
      {:ok, saved, cut?}
    else
      {:error, reason} when is_atom(reason) -> {:error, message(reason, format_of(name))}
      {:error, message} -> {:error, message}
    end
  end

  defp format(name) do
    case Map.fetch(@formats, name |> Path.extname() |> String.downcase()) do
      {:ok, format} -> {:ok, format}
      :error -> {:error, :unsupported}
    end
  end

  defp format_of(name), do: Map.get(@formats, name |> Path.extname() |> String.downcase())

  defp read(path) do
    case File.stat(path) do
      {:ok, %{size: 0}} -> {:error, :empty}
      {:ok, %{size: size}} when size > @max_bytes -> {:error, :too_big}
      {:ok, _} -> with({:error, _} <- File.read(path), do: {:error, :unreadable})
      _ -> {:error, :unreadable}
    end
  end

  # The file must really be what its name says.
  defp check_kind(:pdf, bin) do
    if :binary.match(binary_part(bin, 0, min(byte_size(bin), 1024)), "%PDF-") != :nomatch,
      do: :ok,
      else: {:error, :wrong_kind}
  end

  defp check_kind(format, <<"PK", 3, 4, _::binary>>) when format in [:docx, :xlsx], do: :ok
  defp check_kind(format, _bin) when format in [:docx, :xlsx], do: {:error, :wrong_kind}

  defp check_kind(:csv, bin) do
    if :binary.match(binary_part(bin, 0, min(byte_size(bin), 8192)), <<0>>) == :nomatch,
      do: :ok,
      else: {:error, :wrong_kind}
  end

  defp convert(:csv, bin, _path, name), do: Csv.convert(bin, name)

  defp convert(:pdf, _bin, path, name) do
    work = Files.temp_dir()

    try do
      Pdf.convert(path, name, work)
    after
      File.rm_rf(work)
    end
  end

  defp convert(format, bin, _path, name) do
    main = if format == :docx, do: "word/document.xml", else: "xl/workbook.xml"

    with {:ok, zip} <- Zip.open(bin),
         true <- Zip.has?(zip, main) || {:error, :wrong_kind} do
      read = &Zip.read(zip, &1)

      case Restore.find(read, Zip.names(zip), format) do
        {:ok, data} -> {:restore, data}
        :none when format == :docx -> Word.convert(read, name)
        :none -> Excel.convert(read, name)
      end
    end
  end

  defp attrs({:restore, data}, name) do
    attrs = %{
      "title" => title(data.title, name),
      "amount" => Money.to_input(data.amount_paise),
      "content" => data.content
    }

    with :ok <- fits(data.content), do: {:ok, attrs, data.images, false}
  end

  defp attrs({:ok, %{blocks: blocks} = note}, name) do
    {doc, cut?} = Doc.doc(blocks)

    attrs = %{
      "title" => title(note.title, name),
      "amount" => Money.to_input(note.amount_paise),
      "content" => doc
    }

    with :ok <- fits(doc), do: {:ok, attrs, note.images, cut?}
  end

  defp attrs({:error, _} = error, _name), do: error

  defp fits(doc) do
    case Content.clean(doc, nil) do
      {:ok, _} -> :ok
      {:error, message} -> {:error, message}
    end
  end

  defp title(title, name) do
    [title, Path.rootname(Path.basename(name)), "Imported note"]
    |> Enum.map(&(&1 |> to_string() |> String.trim() |> String.slice(0, 200)))
    |> Enum.find(&(&1 != ""))
  end

  defp save(actor, attrs, images, name, format) do
    case Notes.import_note(actor, attrs, images, %{file: name, format: to_string(format)}) do
      {:ok, note} ->
        {:ok, note}

      {:error, :forbidden} ->
        {:error, "You cannot add notes."}

      {:error, message} when is_binary(message) ->
        {:error, message}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, changeset_message(changeset)}

      {:error, {:not_saved, _}} ->
        {:error, "The note could not be saved. Please try again."}
    end
  end

  defp changeset_message(changeset) do
    case changeset.errors do
      [{_field, {message, _}} | _] -> "The note could not be saved: #{message}."
      [] -> "The note could not be saved. Please try again."
    end
  end

  defp message(:unsupported, _),
    do: "OSNotepad can import PDF, Word (.docx), Excel (.xlsx) and CSV files."

  defp message(:empty, _), do: "This file is empty."
  defp message(:too_big, _), do: "This file is too large to import (the limit is 20 MB)."
  defp message(:unreadable, _), do: "This file could not be opened. Please choose it again."

  defp message(:wrong_kind, format),
    do: "This is not #{kind_name(format)}, although its name says so."

  defp message(:bad_zip, format),
    do: "This #{short_name(format)} is damaged and could not be read."

  defp message(:bad_xml, format),
    do: "This #{short_name(format)} could not be read. Save it again and try once more."

  defp message(:not_word, _),
    do: "This Word file could not be read. Save it again in Word and try once more."

  defp message(:not_excel, _),
    do: "This Excel file could not be read. Save it again in Excel and try once more."

  defp message(:not_csv, _), do: "This CSV file could not be read."
  defp message(:not_pdf, _), do: "This PDF could not be read. It may be damaged."

  defp message(:encrypted, _),
    do: "This PDF is protected with a password. Remove the password and try again."

  defp message(:no_text, _),
    do: "This PDF has no text that can be read (it may be a scanned image)."

  defp message(:no_pdf_tool, _), do: "PDF import is not available in this copy of OSNotepad."
  defp message(:too_long, _), do: "Reading this file took too long."
  defp message(_, _), do: "This file could not be imported."

  defp kind_name(:pdf), do: "a PDF file"
  defp kind_name(:docx), do: "a Word file"
  defp kind_name(:xlsx), do: "an Excel file"
  defp kind_name(_), do: "a CSV file"

  defp short_name(:pdf), do: "PDF"
  defp short_name(:docx), do: "Word file"
  defp short_name(:xlsx), do: "Excel file"
  defp short_name(_), do: "file"
end
