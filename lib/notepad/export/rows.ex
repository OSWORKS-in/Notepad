defmodule Notepad.Export.Rows do
  @moduledoc false
  # A note laid out as rows, for the Excel and CSV exports: first the
  # details (title, owner, amount, dates), then the content in reading order,
  # one row per paragraph, list item, code line or table row.
  #
  #   {:heading, level, text, align}
  #   {:text, text, %{align: align, indent: n, style: :plain | :quote | :code | :picture}}
  #   {:table, [{cells, header?}]}
  #   :blank

  alias Notepad.Export.Item

  @type row ::
          {:heading, 1..3, String.t(), String.t()}
          | {:text, String.t(), map()}
          | {:table, [{[String.t()], boolean()}]}
          | :blank

  @doc "The details block: `{label, value}` pairs."
  @spec details(Item.t()) :: [{String.t(), term()}]
  def details(%Item{} = item) do
    [
      {"Title", Item.title(item)},
      {"Owner", item.owner},
      {"Amount (₹)", {:amount, item.amount_paise}},
      {"Created", {:date, item.created}},
      {"Updated", {:date, item.updated}}
    ]
  end

  @doc "The note's content as rows, without blank rows at either end or two in a row."
  @spec content(map() | nil) :: [row()]
  def content(doc) do
    doc
    |> children()
    |> Enum.flat_map(&block(&1, 0, :plain))
    |> squeeze()
  end

  defp block(%{"type" => "paragraph"} = node, indent, style) do
    case inline(node) do
      "" -> [:blank]
      text -> [{:text, text, opts(node, indent, style)}]
    end
  end

  defp block(%{"type" => "heading"} = node, _indent, _style) do
    level = get_in(node, ["attrs", "level"]) || 1
    [{:heading, level, inline(node), align(node)}]
  end

  defp block(%{"type" => "codeBlock"} = node, indent, _style) do
    node
    |> inline()
    |> String.split("\n")
    |> Enum.map(&{:text, &1, %{align: "left", indent: indent, style: :code}})
  end

  defp block(%{"type" => "blockquote"} = node, indent, _style),
    do: Enum.flat_map(children(node), &block(&1, indent + 1, :quote))

  defp block(%{"type" => "bulletList"} = node, indent, style),
    do: list(node, indent, style, fn _ -> "• " end)

  defp block(%{"type" => "orderedList"} = node, indent, style) do
    start = get_in(node, ["attrs", "start"]) || 1
    list(node, indent, style, &"#{start + &1}. ")
  end

  defp block(%{"type" => "taskList"} = node, indent, style) do
    node
    |> children()
    |> Enum.flat_map(fn item ->
      box = if get_in(item, ["attrs", "checked"]), do: "☑ ", else: "☐ "
      list_item(item, indent, style, box)
    end)
  end

  defp block(%{"type" => "table"} = node, _indent, _style) do
    rows =
      for row <- children(node) do
        cells = children(row)
        header? = cells != [] and Enum.all?(cells, &(&1["type"] == "tableHeader"))
        {Enum.map(cells, &cell_text/1), header?}
      end

    if rows == [], do: [], else: [{:table, rows}]
  end

  defp block(%{"type" => "image", "attrs" => attrs}, indent, _style) do
    text =
      case attrs["alt"] do
        alt when is_binary(alt) and alt != "" -> "[Picture: #{alt}]"
        _ -> "[Picture]"
      end

    [{:text, text, %{align: "left", indent: indent, style: :picture}}]
  end

  defp block(%{"type" => "horizontalRule"}, _indent, _style), do: [:blank]
  defp block(_node, _indent, _style), do: []

  defp list(node, indent, style, marker) do
    node
    |> children()
    |> Enum.with_index()
    |> Enum.flat_map(fn {item, i} -> list_item(item, indent, style, marker.(i)) end)
  end

  # The first paragraph of an item carries the bullet, number or box; the
  # rest of the item sits one step further in.
  defp list_item(item, indent, style, mark) do
    case Enum.flat_map(children(item), &block(&1, indent + 1, style)) do
      [{:text, text, opts} | rest] -> [{:text, mark <> text, %{opts | indent: indent}} | rest]
      [:blank | rest] -> [{:text, String.trim_trailing(mark), opts(%{}, indent, style)} | rest]
      rows -> [{:text, String.trim_trailing(mark), opts(%{}, indent, style)} | rows]
    end
  end

  defp cell_text(cell) do
    cell
    |> children()
    |> Enum.map(&Notepad.Notes.Content.derive_body(%{"content" => [&1]}))
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp opts(node, indent, style) do
    own = get_in(node, ["attrs", "indent"]) || 0
    %{align: align(node), indent: indent + own, style: style}
  end

  defp align(node) do
    case get_in(node, ["attrs", "textAlign"]) do
      a when a in ["center", "right", "justify"] -> a
      _ -> "left"
    end
  end

  defp inline(node) do
    node
    |> children()
    |> Enum.map_join(fn
      %{"type" => "text", "text" => text} -> text
      %{"type" => "hardBreak"} -> "\n"
      _ -> ""
    end)
  end

  defp children(%{"content" => list}) when is_list(list), do: list
  defp children(_), do: []

  defp squeeze(rows) do
    rows
    |> Enum.chunk_by(&(&1 == :blank))
    |> Enum.flat_map(fn
      [:blank | _] -> [:blank]
      run -> run
    end)
    |> Enum.drop_while(&(&1 == :blank))
    |> Enum.reverse()
    |> Enum.drop_while(&(&1 == :blank))
    |> Enum.reverse()
  end
end
