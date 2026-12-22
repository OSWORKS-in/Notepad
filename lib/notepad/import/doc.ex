defmodule Notepad.Import.Doc do
  @moduledoc false
  # Builds the note's formatted text (see Notepad.Notes.Content) from what an
  # importer read, and keeps it within what a note can hold.

  @max_nodes 50_000
  @max_bytes 1_800_000
  @max_text 95_000
  @cut "Only the first part of the file was imported."

  @doc "A text node, or nil for empty text."
  def text("", _marks), do: nil
  def text(text, []), do: %{"type" => "text", "text" => text}

  def text(text, marks),
    do: %{"type" => "text", "text" => text, "marks" => Enum.map(marks, &%{"type" => &1})}

  @doc "A paragraph, with `textAlign` and `indent` when given."
  def para(inlines, attrs \\ %{}), do: node("paragraph", inlines, attrs(attrs))

  @doc "A heading, level 1 to 3."
  def heading(level, inlines, attrs \\ %{}),
    do: node("heading", inlines, Map.put(attrs(attrs), "level", level |> max(1) |> min(3)))

  @doc "A code block from lines of text."
  def code(lines) do
    case Enum.join(lines, "\n") do
      "" -> %{"type" => "codeBlock"}
      text -> %{"type" => "codeBlock", "content" => [text(text, [])]}
    end
  end

  def quote(blocks), do: %{"type" => "blockquote", "content" => non_empty(blocks)}

  @doc "A list: `type` is :bullet, :ordered or :task; each item is `{blocks, checked?}`."
  def list(:bullet, items), do: %{"type" => "bulletList", "content" => Enum.map(items, &item/1)}
  def list(:ordered, items), do: list(:ordered, items, 1)

  def list(:task, items) do
    %{
      "type" => "taskList",
      "content" =>
        for {blocks, checked} <- items do
          %{
            "type" => "taskItem",
            "attrs" => %{"checked" => checked},
            "content" => non_empty(blocks)
          }
        end
    }
  end

  def list(:ordered, items, start) do
    %{
      "type" => "orderedList",
      "attrs" => %{"start" => start},
      "content" => Enum.map(items, &item/1)
    }
  end

  defp item({blocks, _}), do: %{"type" => "listItem", "content" => non_empty(blocks)}

  @doc "A table from rows of `{cells, header?}`, each cell a list of blocks or a string."
  def table([]), do: nil

  def table(rows) do
    columns = rows |> Enum.map(fn {cells, _} -> length(cells) end) |> Enum.max()

    %{
      "type" => "table",
      "content" =>
        for {cells, header?} <- rows do
          cells = cells ++ List.duplicate("", columns - length(cells))
          type = if header?, do: "tableHeader", else: "tableCell"

          %{
            "type" => "tableRow",
            "content" => for(cell <- cells, do: %{"type" => type, "content" => cell(cell)})
          }
        end
    }
  end

  defp cell(text) when is_binary(text), do: [lines_para(text)]
  defp cell(blocks), do: non_empty(blocks)

  @doc "A paragraph from text whose line breaks are kept."
  def lines_para(text, attrs \\ %{}) do
    inlines =
      text
      |> String.split(~r/\r\n|\n|\r/)
      |> Enum.map(&text(&1, []))
      |> Enum.intersperse(%{"type" => "hardBreak"})
      |> Enum.reject(&is_nil/1)

    para(inlines, attrs)
  end

  @doc "A picture placeholder; the importer swaps `import:<key>` for the saved picture."
  def image(key, alt \\ nil) do
    attrs = %{"src" => "import:" <> key}

    attrs =
      if is_binary(alt) and alt != "",
        do: Map.put(attrs, "alt", String.slice(alt, 0, 255)),
        else: attrs

    %{"type" => "image", "attrs" => attrs}
  end

  def rule, do: %{"type" => "horizontalRule"}

  defp node(type, inlines, attrs) do
    inlines = inlines |> Enum.reject(&is_nil/1) |> trim_breaks()

    %{"type" => type}
    |> then(&if(inlines == [], do: &1, else: Map.put(&1, "content", inlines)))
    |> then(&if(attrs == %{}, do: &1, else: Map.put(&1, "attrs", attrs)))
  end

  defp trim_breaks(inlines) do
    inlines
    |> Enum.drop_while(&(&1["type"] == "hardBreak"))
    |> Enum.reverse()
    |> Enum.drop_while(&(&1["type"] == "hardBreak"))
    |> Enum.reverse()
  end

  defp attrs(attrs) do
    attrs
    |> Enum.flat_map(fn
      {:align, a} when a in ["center", "right", "justify"] -> [{"textAlign", a}]
      {:indent, n} when is_integer(n) and n > 0 -> [{"indent", min(n, 6)}]
      {k, v} when is_binary(k) -> [{k, v}]
      _ -> []
    end)
    |> Map.new()
  end

  defp non_empty([]), do: [%{"type" => "paragraph"}]

  defp non_empty(blocks),
    do: Enum.reject(blocks, &is_nil/1) |> then(&if(&1 == [], do: non_empty([]), else: &1))

  @doc """
  The document for `blocks`, cut to what a note can hold. When something was
  cut, the note ends with a line saying so. Returns `{doc, cut?}`.
  """
  @spec doc([map() | nil]) :: {map(), boolean()}
  def doc(blocks) do
    blocks = blocks |> Enum.reject(&is_nil/1) |> drop_empty_edges()
    {kept, cut?} = fit(blocks, {0, 0, 0}, [])
    blocks = if cut?, do: kept ++ [para([text(@cut, ["italic"])])], else: kept
    blocks = if blocks == [], do: [%{"type" => "paragraph"}], else: blocks
    {%{"type" => "doc", "content" => blocks}, cut?}
  end

  defp drop_empty_edges(blocks) do
    empty? = &(&1 == %{"type" => "paragraph"})

    blocks
    |> Enum.drop_while(empty?)
    |> Enum.reverse()
    |> Enum.drop_while(empty?)
    |> Enum.reverse()
  end

  defp fit([], _used, acc), do: {Enum.reverse(acc), false}

  defp fit([block | rest], used, acc) do
    case add(used, measure(block)) do
      {:ok, used} ->
        fit(rest, used, [block | acc])

      :full ->
        case block do
          %{"type" => "table", "content" => [_, _ | _] = rows} ->
            {Enum.reverse(acc) ++ cut_table(block, rows, used), true}

          _ ->
            {Enum.reverse(acc), true}
        end
    end
  end

  defp cut_table(table, rows, used) do
    {kept, _} =
      Enum.reduce_while(rows, {[], used}, fn row, {kept, used} ->
        case add(used, measure(row)) do
          {:ok, used} -> {:cont, {[row | kept], used}}
          :full -> {:halt, {kept, used}}
        end
      end)

    if kept == [], do: [], else: [%{table | "content" => Enum.reverse(kept)}]
  end

  defp add({n, b, t}, {n2, b2, t2}) do
    if n + n2 > @max_nodes or b + b2 > @max_bytes or t + t2 > @max_text,
      do: :full,
      else: {:ok, {n + n2, b + b2, t + t2}}
  end

  defp measure(node) do
    {nodes, text} = count(node, {0, 0})
    {nodes, byte_size(Jason.encode!(node)), text}
  end

  defp count(%{"type" => "text", "text" => text}, {n, t}), do: {n + 1, t + String.length(text)}

  defp count(%{"content" => list}, {n, t}) when is_list(list),
    do: Enum.reduce(list, {n + 1, t + 1}, &count/2)

  defp count(_node, {n, t}), do: {n + 1, t + 1}
end
