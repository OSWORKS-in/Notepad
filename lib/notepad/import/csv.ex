defmodule Notepad.Import.Csv do
  @moduledoc false
  # Reads a CSV file. OSNotepad's own CSV export (the details block, then the
  # note line by line) and the older one-row export are read back as the
  # note; any other CSV becomes a table. The separator (comma, semicolon or
  # tab) is taken from the first line.

  alias Notepad.Import.Layout
  alias Notepad.Notes.Content

  NimbleCSV.define(Notepad.Import.Csv.Comma, separator: ",", escape: "\"")
  NimbleCSV.define(Notepad.Import.Csv.Semicolon, separator: ";", escape: "\"")
  NimbleCSV.define(Notepad.Import.Csv.Tab, separator: "\t", escape: "\"")

  @old_header ["Note ID", "Title", "Owner", "Amount (Rs)", "Created", "Updated", "Body"]
  @max_rows 10_000

  @doc "Converts CSV text: `%{title, amount_paise, blocks, images}`."
  @spec convert(binary(), String.t()) :: {:ok, map()} | {:error, atom()}
  def convert(bin, filename) do
    text = bin |> strip_bom() |> to_utf8()

    with true <- is_binary(text) and String.valid?(text),
         {:ok, rows} <- parse(text) do
      {:ok, note(rows, Path.rootname(filename))}
    else
      _ -> {:error, :not_csv}
    end
  end

  defp strip_bom(<<0xEF, 0xBB, 0xBF, rest::binary>>), do: rest
  defp strip_bom(bin), do: bin

  # Excel on Windows may save CSV as Windows-1252; read it as Latin-1 then.
  defp to_utf8(bin) do
    if String.valid?(bin), do: bin, else: :unicode.characters_to_binary(bin, :latin1)
  end

  defp parse(text) do
    first = text |> String.split(~r/\r\n|\n|\r/, parts: 2) |> hd()

    parser =
      [
        {Notepad.Import.Csv.Comma, ","},
        {Notepad.Import.Csv.Semicolon, ";"},
        {Notepad.Import.Csv.Tab, "\t"}
      ]
      |> Enum.max_by(fn {_, sep} -> first |> String.split(sep) |> length() end)
      |> elem(0)

    rows =
      text
      |> String.replace(~r/\r\n?/, "\n")
      |> parser.parse_string(skip_headers: false)
      |> Enum.take(@max_rows)

    {:ok, rows}
  rescue
    _ -> :error
  end

  defp note([@old_header, [_id, title, _owner, amount, _created, _updated, body]], stem) do
    %{
      title: blank(title, stem),
      amount_paise: amount(amount),
      blocks: Content.from_text(body)["content"],
      images: []
    }
  end

  defp note(rows, stem) do
    uniform? = rows |> Enum.map(&length/1) |> Enum.uniq() |> length() <= 1

    rows =
      for cells <- rows do
        cells = Enum.map(cells, &unguard/1)
        filled = Enum.count(cells, &(String.trim(&1) != ""))
        table? = if uniform?, do: filled >= 2, else: length(cells) > 1
        %{cells: cells, table?: table?, bold: [], style: nil}
      end

    if Layout.notepad?(rows) do
      note = Layout.notepad(rows)

      %{note | title: blank(note.title, stem), blocks: header_rows(note.blocks)}
      |> Map.put(:images, [])
    else
      %{title: stem, amount_paise: nil, blocks: [Layout.table(rows)], images: []}
    end
  end

  # CSV has no bold, so each table's first row is taken as its header.
  defp header_rows(blocks) do
    Enum.map(blocks, fn
      %{"type" => "table", "content" => [first, _ | _] = [_ | rest]} = table ->
        cells = Enum.map(first["content"], &Map.put(&1, "type", "tableHeader"))
        %{table | "content" => [%{first | "content" => cells} | rest]}

      block ->
        block
    end)
  end

  # Undoes the export's formula guard: an apostrophe before = + - @.
  defp unguard(<<"'", c, _::binary>> = text) when c in ~c"=+-@\t\r",
    do: binary_part(text, 1, byte_size(text) - 1)

  defp unguard(text), do: text

  defp blank(title, stem) do
    case String.trim(title) do
      "" -> stem
      title -> title
    end
  end

  defp amount(text) do
    case Notepad.Money.parse(text) do
      {:ok, paise} -> paise
      _ -> nil
    end
  end
end
