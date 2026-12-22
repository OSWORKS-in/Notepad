defmodule Notepad.Export do
  @moduledoc """
  Export of notes (FR-18) to PDF, Word (.docx), Excel (.xlsx) or CSV.

  What is exported (`:scope`):

    * `{:note, id}`: one note, in a file named after it (`12 - Rent.pdf`);
    * `{:ids, ids}`: the notes the user selected;
    * `:all`: every note the user can see.

  An Admin may export any note, a User only their own: the notes are always
  looked up through `Notepad.Notes.visible_to/1`, so an ID the user may not
  see is left out, never exported.

  One note is saved as one file, named after it, in the chosen format.
  Several notes are saved as one .zip holding a file per note, whatever the
  format. Each export writes one entry to the activity log.
  """

  import Ecto.Query
  alias Notepad.{Audit, Authz, Backup, LocalTime, Notes, Repo}
  alias Notepad.Export.{CsvFile, Excel, Files, Item, Pdf, Word}
  alias Notepad.Notes.{Asset, Note}

  @formats [:pdf, :docx, :xlsx, :csv]
  # Notes are loaded, and PDFs made, this many at a time.
  @chunk 25

  @type format :: :pdf | :docx | :xlsx | :csv
  @type scope :: :all | {:note, integer()} | {:ids, [integer()]}

  @doc "The formats, in the order the export panel shows them."
  @spec formats() :: [format()]
  def formats, do: @formats

  @doc "A format's name for people: `PDF`, `Word`, `Excel` or `CSV`."
  @spec format_name(format()) :: String.t()
  def format_name(:pdf), do: "PDF"
  def format_name(:docx), do: "Word"
  def format_name(:xlsx), do: "Excel"
  def format_name(:csv), do: "CSV"

  @doc "Reads a format from a form (`\"pdf\"`), or returns `:error`."
  @spec cast_format(term()) :: {:ok, format()} | :error
  def cast_format(format) when format in @formats, do: {:ok, format}

  def cast_format(format) when is_binary(format) do
    Enum.find_value(@formats, :error, &(Atom.to_string(&1) == format && {:ok, &1}))
  end

  def cast_format(_), do: :error

  @doc "Whether PDF export works in this copy of Notepad (its tool is installed)."
  @spec pdf_available?() :: boolean()
  def pdf_available?, do: Pdf.available?()

  @doc """
  Exports notes to a file in `folder` and returns its path and how many notes
  it holds.
  """
  @spec export(Notepad.Accounts.User.t(), %{format: term(), scope: scope(), folder: String.t()}) ::
          {:ok, %{path: String.t(), count: pos_integer(), format: format()}}
          | {:error, :forbidden | String.t()}
  def export(actor, %{format: format, scope: scope, folder: folder}) do
    with :ok <- Authz.authorize(actor, :export_notes),
         {:ok, format} <- check_format(format),
         :ok <- Backup.check_folder(folder),
         {:ok, ids} <- note_ids(actor, scope) do
      single = single(scope, ids)
      path = Files.unique_path(Path.join(folder, file_name(format, single)))
      part = path <> ".part"
      work = Files.temp_dir()

      try do
        with {:ok, count} <- write(format, single, ids, part, work) do
          File.rename!(part, path)
          audit(actor, format, single, count, path, folder)
          {:ok, %{path: path, count: count, format: format}}
        end
      rescue
        e in File.Error ->
          {:error, "The file could not be written (#{:file.format_error(e.reason)})."}
      after
        File.rm(part)
        File.rm_rf(work)
      end
    end
  end

  defp check_format(format) do
    case cast_format(format) do
      {:ok, format} -> {:ok, format}
      :error -> {:error, "Choose PDF, Word, Excel or CSV."}
    end
  end

  # The IDs of the notes to export, newest first, among those the actor may see.
  defp note_ids(actor, scope) do
    query =
      from n in Notes.visible_to(actor),
        order_by: [desc: n.updated_at, desc: n.id],
        select: n.id

    ids =
      case scope do
        :all -> Repo.all(query)
        {:note, id} -> query |> where([n], n.id == ^to_id(id)) |> Repo.all()
        {:ids, ids} -> query |> where([n], n.id in ^Enum.map(ids, &to_id/1)) |> Repo.all()
      end

    case {ids, scope} do
      {[], {:note, _}} -> {:error, "That note could not be found."}
      {[], _} -> {:error, "There are no notes to export."}
      {ids, _} -> {:ok, ids}
    end
  end

  defp to_id(id) when is_integer(id), do: id

  defp to_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {int, ""} -> int
      _ -> -1
    end
  end

  defp to_id(_), do: -1

  # One note, however it was chosen (the open note, one ticked note, or
  # "all" when there is only one), gets a plain file named after it.
  defp single(_scope, [id]), do: id
  defp single(_scope, _ids), do: nil

  # Several notes: a .zip whose name says which format it holds, so exports
  # made one after another in different formats are easy to tell apart.
  defp file_name(format, nil),
    do: Files.bulk_name("#{LocalTime.file_stamp()}-#{ext(format)}", "zip")

  defp file_name(format, id) do
    title = Repo.one!(from n in Note, where: n.id == ^id, select: n.title)
    Files.note_name(id, title, ext(format))
  end

  defp ext(:pdf), do: "pdf"
  defp ext(:docx), do: "docx"
  defp ext(:xlsx), do: "xlsx"
  defp ext(:csv), do: "csv"

  # ── Writing ───────────────────────────────────────────────────────────

  defp write(:csv, id, ids, part, _work) when is_integer(id),
    do: {:ok, CsvFile.write(part, items(ids, false))}

  defp write(:xlsx, id, ids, part, _work) when is_integer(id),
    do: {:ok, Excel.write(part, items(ids, false))}

  # Several notes as Excel or CSV: one file per note, with the same columns
  # and one row, in a .zip.
  defp write(format, nil, ids, part, work) when format in [:csv, :xlsx] do
    names =
      for item <- items(ids, false) do
        name = Files.note_name(item.id, item.title, ext(format))
        path = Path.join(work, name)
        if format == :csv, do: CsvFile.write(path, [item]), else: Excel.write(path, [item])
        name
      end

    zip(part, work, names)
  end

  defp write(:docx, id, ids, part, _work) when is_integer(id) do
    [item] = Enum.to_list(items(ids, true))
    File.write!(part, Word.render(item))
    {:ok, 1}
  end

  defp write(:docx, nil, ids, part, work) do
    names =
      for item <- items(ids, true) do
        name = Files.note_name(item.id, item.title, "docx")
        File.write!(Path.join(work, name), Word.render(item))
        name
      end

    zip(part, work, names)
  end

  defp write(:pdf, id, ids, part, work) when is_integer(id) do
    [item] = Enum.to_list(items(ids, true))

    with :ok <- Pdf.write([{item, part}], work), do: {:ok, 1}
  end

  defp write(:pdf, nil, ids, part, work) do
    out = Path.join(work, "files")
    File.mkdir_p!(out)

    ids
    |> items(true)
    |> Stream.chunk_every(@chunk)
    |> Enum.reduce_while({:ok, []}, fn chunk, {:ok, names} ->
      jobs = for item <- chunk, do: {item, Files.note_name(item.id, item.title, "pdf")}

      case Pdf.write(for({item, name} <- jobs, do: {item, Path.join(out, name)}), work) do
        :ok -> {:cont, {:ok, names ++ Enum.map(jobs, &elem(&1, 1))}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, names} -> zip(part, out, names)
      error -> error
    end
  end

  defp zip(part, dir, names) do
    case Files.zip(part, dir, names) do
      :ok -> {:ok, length(names)}
      {:error, reason} -> {:error, "The .zip file could not be written (#{inspect(reason)})."}
    end
  end

  # The notes, loaded a few at a time, in the order of `ids`. Pictures are
  # loaded only for the formats that show them.
  defp items(ids, pictures?) do
    ids
    |> Stream.chunk_every(@chunk)
    |> Stream.flat_map(fn chunk ->
      rows =
        from(n in Note,
          join: o in assoc(n, :owner),
          where: n.id in ^chunk,
          select: {n, o.username}
        )
        |> Repo.all()
        |> Map.new(fn {note, owner} -> {note.id, {note, owner}} end)

      for id <- chunk, Map.has_key?(rows, id) do
        {note, owner} = rows[id]
        item = Item.new(note, owner)
        if pictures?, do: %{item | assets: assets(item)}, else: item
      end
    end)
  end

  defp assets(item) do
    case Item.image_ids(item.doc) do
      [] ->
        %{}

      ids ->
        from(a in Asset, where: a.note_id == ^item.id and a.id in ^ids)
        |> Repo.all()
        |> Map.new(&{&1.id, &1})
    end
  end

  defp audit(actor, format, single, count, path, folder) do
    details =
      %{
        "format" => Atom.to_string(format),
        "count" => count,
        "file" => Path.basename(path),
        "folder" => folder
      }
      |> then(&if(single, do: Map.put(&1, "note", single), else: &1))

    Audit.log(actor, "export", details: details)
  end
end
