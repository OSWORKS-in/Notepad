defmodule Notepad.Import.Layout do
  @moduledoc false
  # Turns rows of cells (from an Excel sheet or a CSV file) into a note.
  #
  # OSNotepad's own Excel and CSV exports put the details first (Title, Owner,
  # Amount, Created, Updated) and then the note line by line; those lines are
  # read back as headings, paragraphs, lists, checklists, quotes, code and
  # tables. Any other sheet becomes a table.
  #
  # A row is `%{cells: [String.t()], table?: boolean, bold: [boolean], style: map}`,
  # where `style` describes the first cell: `size`, `bold`, `italic`, `mono`
  # and `align` (all optional).

  alias Notepad.Import.Doc

  @labels ["Title", "Owner", "Amount", "Created", "Updated"]
  @indent "    "
  @max_level 5

  @doc "Whether the rows start with OSNotepad's details block."
  @spec notepad?([map()]) :: boolean()
  def notepad?(rows) do
    labels = rows |> Enum.take(5) |> Enum.map(&(&1.cells |> List.first("") |> String.trim()))

    length(labels) == 5 and
      Enum.all?(Enum.zip(labels, @labels), fn {l, w} -> String.starts_with?(l, w) end)
  end

  @doc "Reads OSNotepad's layout: `%{title, amount_paise, blocks}`."
  @spec notepad([map()]) :: map()
  def notepad(rows) do
    {details, content} = Enum.split(rows, 5)

    value = fn label ->
      Enum.find_value(
        details,
        "",
        &(String.starts_with?(hd(&1.cells), label) && Enum.at(&1.cells, 1, ""))
      )
    end

    amount =
      case Notepad.Money.parse(value.("Amount")) do
        {:ok, paise} -> paise
        _ -> nil
      end

    %{title: String.trim(value.("Title")), amount_paise: amount, blocks: blocks(content)}
  end

  @doc "Any rows as one table, the first row as its header. Empty rows and columns at the edges are dropped."
  @spec table([map()]) :: map() | nil
  def table(rows) do
    grid =
      rows
      |> Enum.map(& &1.cells)
      |> drop_empty_rows()
      |> drop_empty_columns()

    case grid do
      [] -> nil
      [only] -> Doc.table([{only, false}])
      [head | rest] -> Doc.table([{head, true} | Enum.map(rest, &{&1, false})])
    end
  end

  defp empty_row?(cells), do: Enum.all?(cells, &(String.trim(&1) == ""))

  defp drop_empty_rows(grid) do
    grid
    |> Enum.drop_while(&empty_row?/1)
    |> Enum.reverse()
    |> Enum.drop_while(&empty_row?/1)
    |> Enum.reverse()
  end

  defp drop_empty_columns([]), do: []

  defp drop_empty_columns(grid) do
    width = grid |> Enum.map(&length/1) |> Enum.max()
    grid = Enum.map(grid, &(&1 ++ List.duplicate("", width - length(&1))))
    used = for i <- 0..(width - 1), Enum.any?(grid, &(String.trim(Enum.at(&1, i)) != "")), do: i

    case used do
      [] -> []
      _ -> Enum.map(grid, fn row -> Enum.slice(row, List.first(used)..List.last(used)) end)
    end
  end

  defp blocks(rows) do
    rows
    |> Enum.map(&line/1)
    |> Enum.reject(&(&1 == :skip))
    |> Enum.chunk_by(&run/1)
    |> Enum.flat_map(&run_blocks/1)
  end

  defp line(%{table?: true} = row) do
    cells = row.cells

    if empty_row?(cells),
      do: :blank,
      else: {:row, cells, row.bold != [] and Enum.all?(row.bold)}
  end

  defp line(row) do
    raw = row.cells |> Enum.find("", &(String.trim(&1) != ""))
    style = row.style || %{}
    {level, text} = indent(raw)
    size = style[:size] || 11

    cond do
      String.trim(raw) == "" -> :blank
      style[:mono] -> {:code, raw}
      Regex.match?(~r/\A\[Picture(: .*)?\]\z/s, String.trim(raw)) -> :skip
      size >= 15 -> {:heading, 1, String.trim(raw), style[:align]}
      size >= 13.5 -> {:heading, 2, String.trim(raw), style[:align]}
      size >= 12 and style[:bold] -> {:heading, 3, String.trim(raw), style[:align]}
      true -> item(text, level, style[:italic] == true, style[:align])
    end
  end

  defp item("• " <> text, level, quote?, _align), do: {:list, :bullet, level, text, quote?}
  defp item("☐ " <> text, level, quote?, _align), do: {:list, {:task, false}, level, text, quote?}
  defp item("☑ " <> text, level, quote?, _align), do: {:list, {:task, true}, level, text, quote?}

  defp item(text, level, quote?, align) do
    case Regex.run(~r/\A(\d{1,6})\. (.*)\z/s, text) do
      [_, n, rest] -> {:list, {:ordered, String.to_integer(n)}, level, rest, quote?}
      _ -> {:text, text, level, quote?, align}
    end
  end

  defp indent(text, level \\ 0)
  defp indent(@indent <> rest, level), do: indent(rest, level + 1)
  defp indent(text, level), do: {level, text}

  defp run(:blank), do: make_ref()
  defp run({:row, _, _}), do: :table
  defp run({:code, _}), do: :code
  defp run({:list, _, _, _, quote?}), do: {:list, quote?}
  defp run({:text, _, _, true, _}), do: :quote
  defp run(_line), do: make_ref()

  defp run_blocks([:blank]), do: [Doc.para([])]

  defp run_blocks([{:row, _, _} | _] = rows),
    do: [Doc.table(for {:row, cells, h} <- rows, do: {cells, h})]

  defp run_blocks([{:code, _} | _] = lines), do: [Doc.code(for {:code, text} <- lines, do: text)]

  defp run_blocks([{:heading, level, text, align}]),
    do: [Doc.heading(level, [Doc.text(text, [])], %{align: align})]

  defp run_blocks([{:text, _, _, true, _} | _] = lines) do
    [Doc.quote(for {:text, text, level, _, align} <- lines, do: para(text, level - 1, align))]
  end

  defp run_blocks([{:text, text, level, false, align}]), do: [para(text, level, align)]

  defp run_blocks([{:list, _, _, _, quote?} | _] = items) do
    lists =
      items
      |> Enum.map(fn {:list, kind, level, text, _} ->
        {kind, level - if(quote?, do: 1, else: 0), text}
      end)
      |> lists()

    if quote?, do: [Doc.quote(lists)], else: lists
  end

  defp para(text, level, align), do: Doc.lines_para(text, %{indent: level, align: align})

  defp lists([]), do: []

  defp lists(items) do
    items
    |> tree()
    |> Enum.chunk_by(fn {{kind, _, _}, _} -> key(kind) end)
    |> Enum.map(fn [{{kind, _, _}, _} | _] = chunk ->
      entries =
        for {{kind, _, text}, children} <- chunk do
          {[Doc.lines_para(text)] ++ lists(children), match?({:task, true}, kind)}
        end

      case kind do
        :bullet -> Doc.list(:bullet, entries)
        {:task, _} -> Doc.list(:task, entries)
        {:ordered, start} -> Doc.list(:ordered, entries, start)
      end
    end)
  end

  defp tree([]), do: []

  defp tree([{_, level, _} = first | rest]) do
    level = clamp(level)
    {children, rest} = Enum.split_while(rest, fn {_, l, _} -> clamp(l) > level end)
    [{first, children} | tree(rest)]
  end

  defp clamp(level), do: level |> max(0) |> min(@max_level)

  defp key(:bullet), do: :bullet
  defp key({:task, _}), do: :task
  defp key({:ordered, _}), do: :ordered
end
