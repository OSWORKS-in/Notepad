defmodule Notepad.Notes.Content do
  @moduledoc """
  The formatted text of a note: a small JSON document tree, written by the
  editor in the browser and checked here before it is saved.

      %{"type" => "doc", "content" => [
        %{"type" => "heading", "attrs" => %{"level" => 1}, "content" => [
          %{"type" => "text", "text" => "Rent", "marks" => [%{"type" => "bold"}]}
        ]}
      ]}

  Only the node types, marks and attributes listed here are accepted, and the
  document is rebuilt from them, so nothing else the browser might send (HTML,
  scripts, styles, links to other sites) is ever stored. When a note is opened,
  the server draws it as HTML with every text and attribute escaped
  (`NotepadWeb.NotesLive.Doc`), and the editor reads that HTML back into this
  same structure.

  The plain text (`derive_body/1`) is what search, the note list, the CSV export
  and the activity log use.
  """

  @max_bytes 2_000_000
  @max_depth 24
  @max_nodes 60_000

  @blocks ~w(paragraph heading blockquote codeBlock bulletList orderedList taskList table
             image horizontalRule)
  @inline ~w(text hardBreak)

  @children %{
    "doc" => @blocks,
    "paragraph" => @inline,
    "heading" => @inline,
    "codeBlock" => ["text", "hardBreak"],
    "blockquote" => @blocks,
    "bulletList" => ["listItem"],
    "orderedList" => ["listItem"],
    "taskList" => ["taskItem"],
    "listItem" => @blocks,
    "taskItem" => @blocks,
    "table" => ["tableRow"],
    "tableRow" => ["tableHeader", "tableCell"],
    "tableHeader" => @blocks,
    "tableCell" => @blocks,
    "image" => [],
    "horizontalRule" => []
  }

  @simple_marks ~w(bold italic underline strike code)
  @aligns ~w(left center right justify)
  @fonts ~w(sans serif mono)
  @colour ~r/\A#[0-9a-fA-F]{6}\z/
  @image_src ~r{\A/notes/(\d+)/assets/(\d+)\z}

  @typedoc "A document as stored: string keys only."
  @type t :: map()

  @doc "The font choices the editor offers."
  def fonts, do: @fonts

  @doc "The largest document accepted, in bytes of JSON."
  def max_bytes, do: @max_bytes

  @doc """
  Checks a document and returns a clean copy of it, holding only what is
  allowed. `note_id` is the note it belongs to: images must be that note's
  own (a new note, `nil`, has none yet).
  """
  @spec clean(term(), integer() | nil) :: {:ok, t()} | {:error, String.t()}
  def clean(%{"type" => "doc"} = doc, note_id) do
    if byte_size(Jason.encode!(doc)) > @max_bytes do
      {:error, "is too long"}
    else
      try do
        {node, _count} = node(doc, "doc", note_id, 0, 0)
        {:ok, node}
      catch
        {:invalid, message} -> {:error, message}
      end
    end
  end

  def clean(_other, _note_id), do: {:error, "is not a document"}

  defp node(%{"type" => "text"} = n, _parent, _note_id, _depth, count) do
    case n["text"] do
      text when is_binary(text) and text != "" ->
        node = %{"type" => "text", "text" => text}
        marks = marks(n["marks"])
        {if(marks == [], do: node, else: Map.put(node, "marks", marks)), count + 1}

      _ ->
        invalid("has an empty or broken piece of text")
    end
  end

  defp node(%{"type" => type} = n, _parent, note_id, depth, count) when is_binary(type) do
    allowed =
      Map.get(@children, type) || invalid("has an unknown part: #{String.slice(type, 0, 40)}")

    if depth > @max_depth, do: invalid("is nested too deeply")
    if count > @max_nodes, do: invalid("has too many parts")

    {children, count} =
      case n["content"] do
        nil ->
          {[], count}

        list when is_list(list) ->
          Enum.flat_map_reduce(list, count + 1, fn child, acc ->
            child_type = is_map(child) && child["type"]

            cond do
              child_type == "text" and child["text"] in [nil, ""] ->
                {[], acc}

              child_type in allowed ->
                {child, acc} = node(child, type, note_id, depth + 1, acc)
                {[child], acc}

              true ->
                invalid("has a part in the wrong place")
            end
          end)

        _ ->
          invalid("is broken")
      end

    node = %{"type" => type}
    node = if children == [], do: node, else: Map.put(node, "content", children)
    attrs = attrs(type, n["attrs"] || %{}, note_id)
    {if(attrs == %{}, do: node, else: Map.put(node, "attrs", attrs)), count}
  end

  defp node(_n, _parent, _note_id, _depth, _count), do: invalid("is broken")

  defp attrs(type, attrs, _note_id) when type in ["paragraph", "heading"] and is_map(attrs) do
    base =
      if type == "heading" do
        case attrs["level"] do
          level when level in [1, 2, 3] -> %{"level" => level}
          _ -> invalid("has a heading of an unknown size")
        end
      else
        %{}
      end

    base
    |> put_if(
      attrs["textAlign"] in @aligns and attrs["textAlign"] != "left",
      "textAlign",
      attrs["textAlign"]
    )
    |> put_if(is_integer(attrs["indent"]) and attrs["indent"] in 1..6, "indent", attrs["indent"])
  end

  defp attrs("orderedList", attrs, _note_id) when is_map(attrs) do
    put_if(
      %{},
      is_integer(attrs["start"]) and attrs["start"] in 2..99_999,
      "start",
      attrs["start"]
    )
  end

  defp attrs("taskItem", attrs, _note_id) when is_map(attrs) do
    %{"checked" => attrs["checked"] == true}
  end

  defp attrs("image", attrs, note_id) when is_map(attrs) do
    src = attrs["src"]

    with true <- is_binary(src) and is_integer(note_id),
         [_, note, _asset] <- Regex.run(@image_src, src),
         true <- String.to_integer(note) == note_id do
      alt = if is_binary(attrs["alt"]), do: String.slice(attrs["alt"], 0, 255), else: ""
      put_if(%{"src" => src}, alt != "", "alt", alt)
    else
      _ -> invalid("has a picture from somewhere else")
    end
  end

  defp attrs(_type, attrs, _note_id) when is_map(attrs), do: %{}
  defp attrs(_type, _attrs, _note_id), do: invalid("is broken")

  defp marks(nil), do: []

  defp marks(marks) when is_list(marks) and length(marks) <= 10 do
    marks
    |> Enum.map(&mark/1)
    |> Enum.uniq_by(& &1["type"])
  end

  defp marks(_), do: invalid("has broken formatting")

  defp mark(%{"type" => type}) when type in @simple_marks, do: %{"type" => type}

  defp mark(%{"type" => "textStyle", "attrs" => attrs}) when is_map(attrs) do
    clean =
      %{}
      |> put_if(is_binary(attrs["color"]) and attrs["color"] =~ @colour, "color", attrs["color"])
      |> put_if(attrs["fontFamily"] in @fonts, "fontFamily", attrs["fontFamily"])

    if clean == %{},
      do: invalid("has broken formatting"),
      else: %{"type" => "textStyle", "attrs" => clean}
  end

  defp mark(%{"type" => "highlight", "attrs" => %{"color" => color}})
       when is_binary(color) do
    if color =~ @colour,
      do: %{"type" => "highlight", "attrs" => %{"color" => color}},
      else: invalid("has broken formatting")
  end

  defp mark(_), do: invalid("has formatting that is not allowed")

  defp put_if(map, true, key, value), do: Map.put(map, key, value)
  defp put_if(map, _, _key, _value), do: map

  defp invalid(message), do: throw({:invalid, message})

  @doc """
  A document holding `text` as plain paragraphs, one per line. Used for notes
  written before formatting existed.

      iex> Notepad.Notes.Content.from_text("a\\nb")
      %{"type" => "doc", "content" => [
        %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => "a"}]},
        %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => "b"}]}
      ]}
  """
  @spec from_text(String.t() | nil) :: t()
  def from_text(text) do
    paragraphs =
      (text || "")
      |> String.split(~r/\r\n|\n|\r/)
      |> Enum.map(fn
        "" -> %{"type" => "paragraph"}
        line -> %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => line}]}
      end)

    %{"type" => "doc", "content" => paragraphs}
  end

  @doc """
  The plain text of a document: one line per paragraph, `- ` before list
  items, `[ ]` / `[x]` before checklist items, tabs between table cells.
  """
  @spec derive_body(t() | nil) :: String.t()
  def derive_body(nil), do: ""

  def derive_body(doc) do
    doc |> blocks("") |> Enum.join("\n") |> String.trim_trailing()
  end

  defp blocks(%{"content" => children}, prefix) when is_list(children) do
    Enum.flat_map(children, &block(&1, prefix))
  end

  defp blocks(_node, _prefix), do: []

  defp block(%{"type" => type} = node, prefix)
       when type in ["paragraph", "heading", "codeBlock"] do
    node |> inline_text() |> String.split("\n") |> Enum.map(&(prefix <> &1))
  end

  defp block(%{"type" => "bulletList"} = node, prefix), do: items(node, prefix, fn _ -> "- " end)

  defp block(%{"type" => "orderedList"} = node, prefix) do
    start = get_in(node, ["attrs", "start"]) || 1
    items(node, prefix, fn i -> "#{start + i}. " end)
  end

  defp block(%{"type" => "taskList"} = node, prefix) do
    node
    |> Map.get("content", [])
    |> Enum.flat_map(fn item ->
      mark = if get_in(item, ["attrs", "checked"]), do: "[x] ", else: "[ ] "
      item_lines(item, prefix, mark)
    end)
  end

  defp block(%{"type" => "blockquote"} = node, prefix), do: blocks(node, prefix <> "> ")

  defp block(%{"type" => "table"} = node, prefix) do
    for row <- Map.get(node, "content", []) do
      cells =
        for cell <- Map.get(row, "content", []) do
          cell |> blocks("") |> Enum.join(" ")
        end

      prefix <> Enum.join(cells, "\t")
    end
  end

  defp block(%{"type" => "horizontalRule"}, prefix), do: [prefix <> "---"]
  defp block(_node, _prefix), do: []

  defp items(node, prefix, marker) do
    node
    |> Map.get("content", [])
    |> Enum.with_index()
    |> Enum.flat_map(fn {item, i} -> item_lines(item, prefix, marker.(i)) end)
  end

  defp item_lines(item, prefix, mark) do
    case blocks(item, prefix <> "  ") do
      [] ->
        [prefix <> String.trim_trailing(mark)]

      [first | rest] ->
        [prefix <> mark <> String.replace_prefix(first, prefix <> "  ", "") | rest]
    end
  end

  defp inline_text(%{"content" => children}) when is_list(children) do
    Enum.map_join(children, fn
      %{"type" => "text", "text" => text} -> text
      %{"type" => "hardBreak"} -> "\n"
      _ -> ""
    end)
  end

  defp inline_text(_), do: ""

  @doc "The headings of a document, in order: `[%{level: 1, text: \"Rent\", index: 0}]`."
  @spec outline(t() | nil) :: [%{level: 1..3, text: String.t(), index: non_neg_integer()}]
  def outline(nil), do: []

  def outline(doc) do
    doc
    |> headings([])
    |> Enum.reverse()
    |> Enum.with_index()
    |> Enum.map(fn {{level, text}, i} -> %{level: level, text: text, index: i} end)
  end

  defp headings(%{"type" => "heading"} = node, acc) do
    [{get_in(node, ["attrs", "level"]) || 1, String.trim(inline_text(node))} | acc]
  end

  defp headings(%{"content" => children}, acc) when is_list(children) do
    Enum.reduce(children, acc, &headings/2)
  end

  defp headings(_node, acc), do: acc

  @doc """
  Counts for the note's Info panel. Read time assumes 200 words a minute.

      iex> Notepad.Notes.Content.stats("One two three.\\n\\nFour")
      %{words: 4, characters: 18, paragraphs: 2, read_minutes: 1}
  """
  @spec stats(String.t() | nil) :: %{
          words: non_neg_integer(),
          characters: non_neg_integer(),
          paragraphs: non_neg_integer(),
          read_minutes: non_neg_integer()
        }
  def stats(body) do
    body = body || ""
    words = ~r/[\p{L}\p{N}][\p{L}\p{N}'’\-]*/u |> Regex.scan(body) |> length()
    lines = String.split(body, ~r/\r\n|\n|\r/)

    %{
      words: words,
      characters: lines |> Enum.map(&String.length/1) |> Enum.sum(),
      paragraphs: Enum.count(lines, &(String.trim(&1) != "")),
      read_minutes: if(words == 0, do: 0, else: div(words + 199, 200))
    }
  end

  @doc "The ids of the images a document shows."
  @spec image_ids(t() | nil) :: MapSet.t(integer())
  def image_ids(nil), do: MapSet.new()

  def image_ids(doc), do: doc |> images([]) |> MapSet.new()

  defp images(%{"type" => "image", "attrs" => %{"src" => src}}, acc) do
    case Regex.run(@image_src, src) do
      [_, _note, asset] -> [String.to_integer(asset) | acc]
      _ -> acc
    end
  end

  defp images(%{"content" => children}, acc) when is_list(children),
    do: Enum.reduce(children, acc, &images/2)

  defp images(_node, acc), do: acc
end
