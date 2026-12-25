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

  The plain text (`derive_body/1`) is what search, the note list, the CSV and Excel export
  and the activity log use.
  """

  @max_bytes 2_000_000
  @max_depth 24
  @max_nodes 60_000

  @block_types ~w(paragraph heading blockquote codeBlock bulletList orderedList taskList table
                  image horizontalRule)

  @simple_marks ~w(bold italic underline strike code)
  @aligns ~w(left center right justify)
  @fonts ~w(sans serif mono lato quicksand carlito caladea times)
  @colour ~r/\A#[0-9a-fA-F]{6}\z/
  @image_src ~r{\A/notes/(\d+)/assets/(\d+)\z}
  @hard_break %{"type" => "hardBreak"}
  @empty_paragraph %{"type" => "paragraph"}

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

  Anything the format does not have is repaired rather than refused, so one
  odd piece of formatting never stops a note from saving:

    * empty or broken pieces of text, and anything that is not a node, are dropped;
    * text sitting straight in a container (the document, a list item, a
      table cell, a quote) is put in a paragraph;
    * a block inside a paragraph or heading splits it around the block;
    * a node of an unknown type is replaced by what it holds;
    * a list item, row or cell out of place is fitted into its list or table;
    * a heading level outside 1–3 becomes the nearest one;
    * formatting, colours, fonts and attributes that are not allowed are
      dropped, and the text keeps the rest.

  Only these refuse the save, each with a message the user can act on: a
  document over #{div(@max_bytes, 1_000_000)} MB, more than #{@max_nodes} parts, nesting deeper
  than #{@max_depth} levels, and a picture that belongs to another note.
  """
  @spec clean(term(), integer() | nil) :: {:ok, t()} | {:error, String.t()}
  def clean(%{"type" => "doc"} = doc, note_id) do
    size = byte_size(Jason.encode!(doc))

    if size > @max_bytes do
      {:error, too_long(size)}
    else
      try do
        {content, _count} = blocks(list(doc["content"]), %{note_id: note_id}, 1, 1)
        {:ok, with_content(%{"type" => "doc"}, content)}
      catch
        {:refuse, message} -> {:error, message}
      end
    end
  end

  def clean(_other, _note_id) do
    {:error, "The note's text could not be read. Reload the note and try again."}
  end

  defp too_long(size) do
    # Rounded up, so a note just over the limit never reads as "2.0 MB".
    mb = Float.ceil(size / 1_000_000, 1)

    "The note is too long to save (#{mb} MB; the limit is #{div(@max_bytes, 1_000_000)} MB). " <>
      "Split it into two notes."
  end

  # The children of a container that holds blocks (the document, a quote, a
  # list item, a table cell). Loose inline content is gathered into paragraphs.
  defp blocks(children, ctx, depth, count) do
    guard!(depth, count)

    {out, run, count} =
      Enum.reduce(children, {[], [], count}, fn child, {out, run, count} ->
        count = count + 1

        case type_of(child) do
          type when type in ["text", "hardBreak"] ->
            {out, Enum.reverse(inline_item(child), run), count}

          type when type in @block_types ->
            {nodes, count} = block(child, type, ctx, depth + 1, count)
            {Enum.reverse(nodes, flush(run, out)), [], count}

          type when is_binary(type) ->
            {nodes, count} = blocks(list(child["content"]), ctx, depth + 1, count)
            {Enum.reverse(nodes, flush(run, out)), [], count}

          nil ->
            {out, run, count}
        end
      end)

    {Enum.reverse(flush(run, out)), count}
  end

  defp flush([], out), do: out
  defp flush(run, out), do: [%{"type" => "paragraph", "content" => Enum.reverse(run)} | out]

  defp block(node, type, ctx, depth, count) when type in ["paragraph", "heading"] do
    attrs = text_attrs(type, node["attrs"])
    {segments, count} = inlines(list(node["content"]), ctx, depth, count, [])

    {out, run} =
      segments
      |> Enum.reverse()
      |> Enum.reduce({[], []}, fn
        {:inline, item}, {out, run} -> {out, [item | run]}
        {:blocks, nodes}, {out, run} -> {Enum.reverse(nodes, close(run, type, attrs, out)), []}
      end)

    out = run |> close(type, attrs, out) |> Enum.reverse()
    out = if out == [], do: [with_attrs(%{"type" => type}, attrs)], else: out
    {out, count}
  end

  defp block(node, "codeBlock", _ctx, depth, count) do
    {items, count} = code_items(list(node["content"]), depth, count, [])
    {[with_content(%{"type" => "codeBlock"}, Enum.reverse(items))], count}
  end

  defp block(node, "blockquote", ctx, depth, count) do
    {content, count} = blocks(list(node["content"]), ctx, depth, count)
    {[with_content(%{"type" => "blockquote"}, content)], count}
  end

  defp block(node, type, ctx, depth, count)
       when type in ["bulletList", "orderedList", "taskList"] do
    guard!(depth, count)
    item_type = if type == "taskList", do: "taskItem", else: "listItem"

    {items, count} =
      Enum.reduce(list(node["content"]), {[], count}, fn child, {acc, count} ->
        count = count + 1

        case type_of(child) do
          kind when kind in ["listItem", "taskItem"] ->
            {content, count} = blocks(list(child["content"]), ctx, depth + 1, count)
            {[item(item_type, content, child["attrs"]) | acc], count}

          nil ->
            {acc, count}

          _other ->
            {content, count} = blocks([child], ctx, depth + 1, count)

            if content == [],
              do: {acc, count},
              else: {[item(item_type, content, nil) | acc], count}
        end
      end)

    list_node = with_content(%{"type" => type}, Enum.reverse(items))
    attrs = if type == "orderedList", do: start_attrs(node["attrs"]), else: %{}
    {[with_attrs(list_node, attrs)], count}
  end

  defp block(node, "table", ctx, depth, count) do
    guard!(depth, count)

    {rows, loose, count} =
      Enum.reduce(list(node["content"]), {[], [], count}, fn child, {rows, loose, count} ->
        count = count + 1

        case type_of(child) do
          "tableRow" ->
            {cells, count} = cells(list(child["content"]), ctx, depth + 1, count)
            {add_row(cells, add_row(Enum.reverse(loose), rows)), [], count}

          nil ->
            {rows, loose, count}

          _other ->
            # A cell (or anything else) straight in the table joins a row.
            {cells, count} = cells([child], ctx, depth + 1, count)
            {rows, Enum.reverse(cells, loose), count}
        end
      end)

    case rows |> then(&add_row(Enum.reverse(loose), &1)) |> Enum.reverse() do
      [] -> {[], count}
      rows -> {[%{"type" => "table", "content" => rows}], count}
    end
  end

  defp block(node, "image", ctx, _depth, count) do
    attrs = map(node["attrs"])
    src = attrs["src"]

    case is_binary(src) && Regex.run(@image_src, src) do
      [_, note, _asset] ->
        if is_integer(ctx.note_id) and String.to_integer(note) == ctx.note_id do
          alt = if is_binary(attrs["alt"]), do: String.slice(attrs["alt"], 0, 255), else: ""

          {[%{"type" => "image", "attrs" => put_if(%{"src" => src}, alt != "", "alt", alt)}],
           count}
        else
          refuse!(
            "A picture in this note belongs to another note. " <>
              "Delete it and add it again with the Image button."
          )
        end

      _ ->
        # Not one of this app's pictures: it could never be shown.
        {[], count}
    end
  end

  defp block(_node, "horizontalRule", _ctx, _depth, count),
    do: {[%{"type" => "horizontalRule"}], count}

  # The children of a paragraph or heading, as {:inline, item} and, for
  # blocks found inside it, {:blocks, nodes} (newest first).
  defp inlines(children, ctx, depth, count, acc) do
    guard!(depth, count)

    Enum.reduce(children, {acc, count}, fn child, {acc, count} ->
      count = count + 1

      case type_of(child) do
        type when type in ["text", "hardBreak"] ->
          {Enum.reduce(inline_item(child), acc, &[{:inline, &1} | &2]), count}

        type when type in @block_types ->
          {nodes, count} = block(child, type, ctx, depth + 1, count)
          {[{:blocks, nodes} | acc], count}

        type when is_binary(type) ->
          inlines(list(child["content"]), ctx, depth + 1, count, acc)

        nil ->
          {acc, count}
      end
    end)
  end

  defp close([], _type, _attrs, out), do: out

  defp close(run, type, attrs, out) do
    node = with_attrs(%{"type" => type, "content" => Enum.reverse(run)}, attrs)
    [node | out]
  end

  # A code block holds only text and line breaks: anything nested in it is
  # read as its text, on a line of its own (newest first).
  defp code_items(children, depth, count, acc) do
    guard!(depth, count)

    Enum.reduce(children, {acc, count}, fn child, {acc, count} ->
      count = count + 1

      case type_of(child) do
        type when type in ["text", "hardBreak"] ->
          {Enum.reverse(inline_item(child), acc), count}

        type when is_binary(type) ->
          case code_items(list(child["content"]), depth + 1, count, []) do
            {[], count} -> {acc, count}
            {inner, count} when acc == [] -> {inner, count}
            {inner, count} -> {inner ++ [@hard_break | acc], count}
          end

        nil ->
          {acc, count}
      end
    end)
  end

  defp cells(children, ctx, depth, count) do
    guard!(depth, count)

    {cells, count} =
      Enum.reduce(children, {[], count}, fn child, {acc, count} ->
        count = count + 1

        case type_of(child) do
          type when type in ["tableCell", "tableHeader"] ->
            {content, count} = blocks(list(child["content"]), ctx, depth + 1, count)
            {[cell(type, content) | acc], count}

          nil ->
            {acc, count}

          _other ->
            {content, count} = blocks([child], ctx, depth + 1, count)
            if content == [], do: {acc, count}, else: {[cell("tableCell", content) | acc], count}
        end
      end)

    {Enum.reverse(cells), count}
  end

  defp cell(type, []), do: %{"type" => type, "content" => [@empty_paragraph]}
  defp cell(type, content), do: %{"type" => type, "content" => content}

  defp add_row([], rows), do: rows
  defp add_row(cells, rows), do: [%{"type" => "tableRow", "content" => cells} | rows]

  defp item(type, content, attrs) do
    node = %{
      "type" => type,
      "content" => if(content == [], do: [@empty_paragraph], else: content)
    }

    if type == "taskItem",
      do: Map.put(node, "attrs", %{"checked" => map(attrs)["checked"] == true}),
      else: node
  end

  defp inline_item(%{"type" => "text"} = n) do
    case n["text"] do
      text when is_binary(text) and text != "" ->
        node = %{"type" => "text", "text" => text}
        marks = marks(n["marks"])
        [if(marks == [], do: node, else: Map.put(node, "marks", marks))]

      _ ->
        []
    end
  end

  defp inline_item(%{"type" => "hardBreak"}), do: [@hard_break]

  defp text_attrs(type, attrs) do
    attrs = map(attrs)
    base = if type == "heading", do: %{"level" => level(attrs["level"])}, else: %{}

    base
    |> put_if(
      attrs["textAlign"] in @aligns and attrs["textAlign"] != "left",
      "textAlign",
      attrs["textAlign"]
    )
    |> put_if(is_integer(attrs["indent"]) and attrs["indent"] in 1..6, "indent", attrs["indent"])
  end

  defp level(level) when is_integer(level), do: level |> max(1) |> min(3)

  defp level(level) when is_binary(level) do
    case Integer.parse(level) do
      {n, _} -> level(n)
      :error -> 1
    end
  end

  defp level(_), do: 1

  defp start_attrs(attrs) do
    start = map(attrs)["start"]
    put_if(%{}, is_integer(start) and start in 2..99_999, "start", start)
  end

  defp marks(marks) when is_list(marks) do
    marks
    |> Enum.take(20)
    |> Enum.flat_map(&mark/1)
    |> Enum.uniq_by(& &1["type"])
  end

  defp marks(_), do: []

  defp mark(%{"type" => type}) when type in @simple_marks, do: [%{"type" => type}]

  defp mark(%{"type" => "textStyle", "attrs" => attrs}) when is_map(attrs) do
    clean =
      %{}
      |> put_if(is_binary(attrs["color"]) and attrs["color"] =~ @colour, "color", attrs["color"])
      |> put_if(attrs["fontFamily"] in @fonts, "fontFamily", attrs["fontFamily"])

    if clean == %{}, do: [], else: [%{"type" => "textStyle", "attrs" => clean}]
  end

  defp mark(%{"type" => "highlight", "attrs" => %{"color" => color}})
       when is_binary(color) do
    if color =~ @colour,
      do: [%{"type" => "highlight", "attrs" => %{"color" => color}}],
      else: []
  end

  defp mark(_), do: []

  defp guard!(depth, _count) when depth > @max_depth do
    refuse!(
      "The note has lists or quotes nested more than #{@max_depth} levels deep. " <>
        "Remove some of the nesting to save it."
    )
  end

  defp guard!(_depth, count) when count > @max_nodes do
    refuse!(
      "The note has too many parts to save (more than #{@max_nodes} paragraphs, " <>
        "list items, table cells and pieces of text). Split it into two notes."
    )
  end

  defp guard!(_depth, _count), do: :ok

  defp type_of(%{"type" => type}) when is_binary(type), do: type
  defp type_of(_), do: nil

  defp list(list) when is_list(list), do: list
  defp list(_), do: []

  defp map(map) when is_map(map), do: map
  defp map(_), do: %{}

  defp with_content(node, []), do: node
  defp with_content(node, content), do: Map.put(node, "content", content)

  defp with_attrs(node, attrs) when attrs == %{}, do: node
  defp with_attrs(node, attrs), do: Map.put(node, "attrs", attrs)

  defp put_if(map, true, key, value), do: Map.put(map, key, value)
  defp put_if(map, _, _key, _value), do: map

  defp refuse!(message), do: throw({:refuse, message})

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

  @doc """
  Whether a document holds nothing: no text, picture, table or divider. It may
  come straight from the editor, not cleaned yet.

      iex> Notepad.Notes.Content.blank?(Notepad.Notes.Content.from_text(" \\n"))
      true

      iex> Notepad.Notes.Content.blank?(Notepad.Notes.Content.from_text("Milk"))
      false
  """
  @spec blank?(term()) :: boolean()
  def blank?(%{"type" => type}) when type in ["image", "table", "horizontalRule"], do: false

  def blank?(%{"type" => "text", "text" => text}) when is_binary(text),
    do: String.trim(text) == ""

  def blank?(%{"content" => children}) when is_list(children), do: Enum.all?(children, &blank?/1)
  def blank?(_other), do: true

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
end
