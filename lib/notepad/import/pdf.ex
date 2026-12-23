defmodule Notepad.Import.Pdf do
  @moduledoc false
  # PDF: read by the PDF tool (`osworks-notepad-pdf --read`). A PDF Notepad
  # exported carries the note itself as an attachment; any other PDF gives
  # its lines of text with where they sit and their size, from which the
  # note's headings, paragraphs and lists are put back together here.

  require Logger
  alias Notepad.Export.{Pdf, Restore}
  alias Notepad.Import.Doc

  @timeout :timer.minutes(2)

  @doc """
  Reads the PDF at `path`. Returns `{:restore, data}` for a PDF Notepad
  exported, `{:ok, converted}` for any other, or an error.
  """
  @spec convert(String.t(), String.t(), String.t()) ::
          {:restore, map()} | {:ok, map()} | {:error, atom()}
  def convert(path, filename, work) do
    if Pdf.available?() do
      out = Path.join(work, "read.json")

      try do
        with {:ok, result} <- run(path, out) do
          from_result(result, filename)
        end
      after
        File.rm(out)
      end
    else
      {:error, :no_pdf_tool}
    end
  end

  defp run(path, out) do
    task =
      Task.async(fn ->
        System.cmd(Pdf.tool(), ["--read", path, "--out", out], stderr_to_stdout: true)
      end)

    case Task.yield(task, @timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, {_, 0}} ->
        with {:ok, json} <- File.read(out),
             {:ok, %{} = result} <- Jason.decode(json) do
          {:ok, result}
        else
          _ -> {:error, :not_pdf}
        end

      {:ok, {output, _}} ->
        Logger.info("PDF import could not read the file: #{String.slice(output, 0, 500)}")
        {:error, :not_pdf}

      nil ->
        {:error, :too_long}
    end
  end

  @doc false
  # What the PDF tool read, as the note to import.
  def from_result(%{"encrypted" => true}, _filename), do: {:error, :encrypted}

  def from_result(%{"note" => note} = result, filename) when is_binary(note) do
    case Restore.decode(note) do
      {:ok, data} -> {:restore, data}
      :error -> from_result(Map.delete(result, "note"), filename)
    end
  end

  def from_result(%{"pages" => pages}, filename) when is_list(pages) do
    case layout(pages) do
      [] ->
        {:error, :no_text}

      blocks ->
        {title, blocks} = title(blocks, filename)
        {:ok, %{title: title, amount_paise: nil, blocks: blocks, images: []}}
    end
  end

  def from_result(_result, _filename), do: {:error, :not_pdf}

  @doc false
  # The pages' lines (from the PDF tool: text, x, right end, baseline y from
  # the top, and font size, in points) as the note's blocks:
  #
  # 1. Running headers and footers are left out: lines near the top or the
  #    bottom of a page that come back on other pages (numbers aside), and
  #    page numbers.
  # 2. The body text is measured: its font size, margins and line spacing.
  # 3. Lines are gathered into blocks, which end at a wider gap, a change of
  #    size, an indented first line or a list marker. A paragraph goes on
  #    over a page break when its last line on the page was full.
  # 4. Bigger text is a heading, the biggest level 1. A short line on its own
  #    shaped like a title ("1. Overview", "THE PLAN") is a level 3 heading.
  # 5. Lines that reach the right margin, or that the next line carries on
  #    in lower case, were wrapped and are joined; the others keep their
  #    line break. Centred and right-aligned text keeps its alignment, and
  #    indented text its indent.
  @spec layout([map()]) :: [map()]
  def layout(pages) do
    case pages |> read_lines() |> drop_running() do
      [] ->
        []

      lines ->
        m = measures(lines)

        lines
        |> segments(m)
        |> Enum.map(&classify(&1, m))
        |> shape_headings(m)
        |> blocks(m)
    end
  end

  # -- Lines --

  defp read_lines(pages) do
    pages
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {%{"lines" => lines, "width" => w, "height" => h}, n}
      when is_list(lines) and is_number(w) and is_number(h) and w > 0 and h > 0 ->
        lines
        |> Enum.flat_map(&read_line(&1, n, w, h))
        |> Enum.dedup_by(&{&1.text, round(&1.x / 3), round(&1.y / 3)})

      _ ->
        []
    end)
  end

  # Letters a font joined into one glyph ("ﬁ" in "ﬁrst"), as letters.
  @ligatures %{
    "ﬀ" => "ff",
    "ﬁ" => "fi",
    "ﬂ" => "fl",
    "ﬃ" => "ffi",
    "ﬄ" => "ffl",
    "ﬅ" => "st",
    "ﬆ" => "st"
  }

  defp read_line(%{"text" => text, "x" => x, "right" => r, "y" => y, "size" => size}, n, w, h)
       when is_binary(text) and is_number(x) and is_number(r) and is_number(y) and
              is_number(size) and size > 0 do
    text =
      text
      |> logical_order()
      |> String.replace(Map.keys(@ligatures), &Map.fetch!(@ligatures, &1))
      |> String.replace(~r/[ \x{00A0}]{2,}/u, " ")
      |> String.replace(~r/ ?\t ?/, "\t")
      |> String.trim()

    if text == "",
      do: [],
      else: [%{text: text, x: x, right: r, y: y, size: size, page: n, width: w, height: h}]
  end

  defp read_line(_line, _n, _w, _h), do: []

  @page_number ~r/\A(?:page\s*)?[-–—]?\s*(?:\d{1,4}|[ivxlc]{1,6})\s*[-–—]?(?:\s*(?:of|\/)\s*\d{1,4})?\z/iu

  # A running header or footer: a line in the top or bottom fifth of the
  # page whose text (numbers aside) comes back at the same height on another
  # page, or a page number near the top or bottom.
  defp drop_running(lines) do
    places =
      lines
      |> Enum.filter(&edge?(&1, 0.2))
      |> Enum.group_by(&running_key/1, &{&1.page, &1.y})

    Enum.reject(lines, fn line ->
      (edge?(line, 0.2) and repeated?(places[running_key(line)], line)) or
        (edge?(line, 0.1) and Regex.match?(@page_number, line.text))
    end)
  end

  defp edge?(line, part), do: line.y < line.height * part or line.y > line.height * (1 - part)

  defp repeated?(places, line),
    do: Enum.any?(places, fn {page, y} -> page != line.page and abs(y - line.y) <= 4 end)

  # The same text in the same size, numbers aside: a title that repeats the
  # header in bigger type stays.
  defp running_key(line) do
    text = line.text |> String.downcase() |> String.replace(~r/\d+/, "#")
    {String.replace(text, ~r/\s+/u, " "), half(line.size)}
  end

  # -- Measures --

  defp measures(lines) do
    body =
      lines
      |> Enum.reduce(%{}, fn l, acc ->
        Map.update(acc, half(l.size), String.length(l.text), &(&1 + String.length(l.text)))
      end)
      |> Enum.max_by(&elem(&1, 1))
      |> elem(0)

    body_lines = Enum.filter(lines, &(abs(&1.size - body) <= 0.6))
    left = mode(body_lines, &round(&1.x))
    right = percentile(Enum.map(body_lines, & &1.right), 0.9)

    lefts =
      for {page, ls} <- Enum.group_by(body_lines, & &1.page), length(ls) >= 3, into: %{} do
        {page, mode(ls, &round(&1.x))}
      end

    gaps =
      body_lines
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.flat_map(fn [a, b] ->
        dy = b.y - a.y
        if a.page == b.page and dy > 0 and dy < body * 3, do: [dy], else: []
      end)

    pitch = gaps |> percentile(0.3) |> Kernel.||(body * 1.2) |> max(body) |> min(body * 2)

    headings =
      lines
      |> Enum.map(&half(&1.size))
      |> Enum.filter(&(&1 >= body * 1.12))
      |> Enum.uniq()
      |> Enum.sort(:desc)

    %{
      body: body,
      left: left,
      right: max(right, left + 1),
      lefts: lefts,
      pitch: pitch,
      headings: headings
    }
  end

  defp half(size), do: Float.round(size * 2.0) / 2

  defp mode(items, fun),
    do:
      items |> Enum.frequencies_by(fun) |> Enum.max_by(&elem(&1, 1), fn -> {0, 0} end) |> elem(0)

  defp percentile([], _p), do: nil

  defp percentile(values, p),
    do: values |> Enum.sort() |> Enum.at(trunc(p * (length(values) - 1)))

  # The page's left and right margins: pages printed for binding shift.
  defp margins(page, m) do
    left = Map.get(m.lefts, page, m.left)
    {left, m.right + (left - m.left)}
  end

  defp full?(line, m) do
    {left, right} = margins(line.page, m)
    line.right >= right - (right - left) * 0.15
  end

  # -- Blocks of lines --

  defp segments(lines, m) do
    lines
    |> Enum.reduce([], fn line, segs ->
      line = Map.put(line, :marker, marker(line.text))

      case segs do
        [%{lines: [prev | _]} = seg | rest] ->
          if same_block?(seg, prev, line, m),
            do: [%{seg | lines: [line | seg.lines], min_x: min(seg.min_x, line.x)} | rest],
            else: [new_segment(line) | segs]

        [] ->
          [new_segment(line)]
      end
    end)
    |> Enum.reverse()
    |> Enum.map(&%{&1 | lines: Enum.reverse(&1.lines)})
  end

  defp new_segment(line) do
    marker = with {kind, rest} <- line.marker, do: {kind, rest, line.x}
    %{lines: [line], size: line.size, page: line.page, marker: marker, min_x: line.x}
  end

  defp same_block?(seg, prev, line, m) do
    dy = line.y - prev.y

    cond do
      line.marker != nil ->
        false

      abs(line.size - prev.size) > 0.6 ->
        false

      line.page != prev.page ->
        {left, _} = margins(line.page, m)
        line.page == prev.page + 1 and full?(prev, m) and abs(line.x - left) < line.size

      dy <= 0 or dy > gap_limit(prev, m) ->
        false

      seg.marker != nil ->
        line.x > elem(seg.marker, 2) + line.size * 0.5 or full?(prev, m)

      abs(line.size - m.body) <= 0.6 ->
        line.x <= seg.min_x + line.size * 1.2

      true ->
        true
    end
  end

  defp gap_limit(prev, m) do
    if abs(prev.size - m.body) <= 0.6, do: m.pitch * 1.35, else: prev.size * 1.6
  end

  # Bullets, with those Word's Symbol and Wingdings fonts give (private-use
  # characters such as U+F0B7).
  @bullet ~r/\A([•●▪◦‣∙·■□➢►▸\-–*\x{F0A7}\x{F0B7}\x{F076}\x{F0D8}\x{F0FC}])\s+/u
  @number ~r/\A\(?(\d{1,3})[.)]\s+/
  @letter ~r/\A\(?([a-z])[.)]\s+/

  # "Phone: 044 …", "Date: 3 May": a label with its value, not a heading.
  @label ~r/\A[\p{L} ]+:\s/u

  # A list marker at the start of a line: {kind, rest of the line, x}.
  defp marker(text) do
    cond do
      Regex.match?(@bullet, text) ->
        {:bullet, Regex.replace(@bullet, text, "", global: false)}

      m = Regex.run(@number, text) ->
        {{:ordered, String.to_integer(Enum.at(m, 1))},
         Regex.replace(@number, text, "", global: false)}

      m = Regex.run(@letter, text) ->
        <<c>> = Enum.at(m, 1)
        {{:ordered, c - ?a + 1}, Regex.replace(@letter, text, "", global: false)}

      true ->
        nil
    end
    |> case do
      {kind, rest} -> if String.trim(rest) == "", do: nil, else: {kind, rest}
      nil -> nil
    end
  end

  defp classify(seg, m) do
    chars = seg.lines |> Enum.map(&String.length(&1.text)) |> Enum.sum()
    level = Enum.find_index(m.headings, &(&1 == half(seg.size)))

    kind =
      cond do
        level != nil and chars <= 200 and length(seg.lines) <= 3 -> {:heading, min(level + 1, 3)}
        seg.marker != nil -> :item
        true -> :para
      end

    Map.put(seg, :kind, kind)
  end

  # A short line on its own, shaped like a heading and followed by text,
  # is a heading even at the body's size ("1. Executive overview"), unless
  # it is a numbered item with others like it in the same list.
  defp shape_headings(segs, m) do
    lonely = segs |> Enum.chunk_by(&item?/1) |> Enum.flat_map(&lonely_items/1) |> MapSet.new()
    padded = segs ++ [nil]

    padded
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.map(fn [seg, next] ->
      if (seg.kind == :para or MapSet.member?(lonely, seg)) and heading_shape?(seg, m) and
           text_follows?(next, hd(seg.lines).text),
         do: %{seg | kind: {:heading, 3}},
         else: seg
    end)
  end

  # The items in a run of list items that have no other item of their kind
  # at the same place.
  defp lonely_items([%{kind: :item} | _] = items) do
    Enum.reject(items, fn seg ->
      Enum.any?(items, fn other ->
        other != seg and list_kind(other) == list_kind(seg) and
          abs(elem(other.marker, 2) - elem(seg.marker, 2)) <= seg.size * 0.6
      end)
    end)
  end

  defp lonely_items(_segs), do: []

  defp heading_shape?(%{lines: [line]} = seg, m) do
    text = line.text

    seg.size >= m.body * 0.85 and String.length(text) <= 80 and
      length(String.split(text)) <= 10 and not String.contains?(text, "\t") and
      Regex.match?(~r/\A[\p{Lu}\d]/u, text) and not Regex.match?(~r/[.,;:!?…]\z/u, text) and
      not Regex.match?(@bullet, text) and not Regex.match?(@label, text)
  end

  defp heading_shape?(_seg, _m), do: false

  defp text_follows?(nil, _text), do: false
  defp text_follows?(%{kind: :para, lines: [_, _ | _]}, _text), do: true
  defp text_follows?(%{kind: :para} = seg, _text), do: String.length(hd(seg.lines).text) > 80

  # Just before a bigger heading only a numbered line or one in capitals is a
  # heading too; any other short line ends the section above.
  defp text_follows?(%{kind: {:heading, _}}, text),
    do: Regex.match?(~r/\A\d/, text) or not Regex.match?(~r/\p{Ll}/u, text)

  defp text_follows?(_seg, _text), do: true

  defp item?(%{kind: :item}), do: true
  defp item?(_seg), do: false

  # -- Note blocks --

  defp blocks(segs, m) do
    segs
    |> Enum.chunk_by(&(&1.kind == :item))
    |> Enum.flat_map(fn
      [%{kind: :item} | _] = items -> items |> list_tree() |> lists(m)
      segs -> Enum.map(segs, &block(&1, m))
    end)
  end

  defp block(%{kind: {:heading, level}} = seg, m) do
    text = seg.lines |> Enum.map_join(" ", & &1.text)
    Doc.heading(level, [Doc.text(text, [])], Map.take(align(seg, m), [:align]))
  end

  defp block(seg, m), do: Doc.lines_para(join(seg.lines, m), align(seg, m))

  # Joins wrapped lines with a space and keeps the other line breaks. A word
  # broken with a hyphen at the end of a full line is put back together.
  defp join(lines, m) do
    lines
    |> Enum.chunk_every(2, 1)
    |> Enum.map_join(fn
      [a, b] -> joined(a, b, m)
      [a] -> a.text
    end)
  end

  defp joined(a, b, m) do
    full? = full?(a, m)

    cond do
      full? and Regex.match?(~r/\p{L}-\z/u, a.text) and Regex.match?(~r/\A\p{Ll}/u, b.text) ->
        String.slice(a.text, 0..-2//1)

      full? and String.ends_with?(a.text, "-") ->
        a.text

      full? or Regex.match?(~r/\A[\p{Ll}(]/u, b.text) ->
        a.text <> " "

      true ->
        a.text <> "\n"
    end
  end

  defp align(seg, m) do
    {left, right} = margins(seg.page, m)
    width = right - left
    center = (left + right) / 2
    lines = seg.lines

    cond do
      Enum.all?(lines, &(abs((&1.x + &1.right) / 2 - center) <= width * 0.04)) and
          Enum.all?(lines, &(&1.x > left + &1.size * 2)) ->
        %{align: "center"}

      Enum.all?(lines, &(abs(&1.right - right) <= &1.size)) and
          Enum.all?(lines, &(&1.x > left + width * 0.3)) ->
        %{align: "right"}

      true ->
        x = lines |> Enum.map(& &1.x) |> Enum.min()
        %{indent: (x - left) |> Kernel./(36) |> round() |> max(0) |> min(3)}
    end
  end

  # List items nested by where their markers sit.
  defp list_tree([]), do: []

  defp list_tree([first | rest]) do
    x = elem(first.marker, 2)
    {children, rest} = Enum.split_while(rest, &(elem(&1.marker, 2) > x + first.size * 0.6))
    [{first, list_tree(children)} | list_tree(rest)]
  end

  defp lists(tree, m) do
    tree
    |> Enum.chunk_by(fn {seg, _} -> list_kind(seg) end)
    |> Enum.map(fn [{first, _} | _] = chunk ->
      items =
        for {seg, children} <- chunk do
          {[item_para(seg, m) | lists(children, m)], false}
        end

      case elem(first.marker, 0) do
        :bullet -> Doc.list(:bullet, items)
        {:ordered, start} -> Doc.list(:ordered, items, start)
      end
    end)
  end

  defp list_kind(%{marker: {{:ordered, _}, _, _}}), do: :ordered
  defp list_kind(_seg), do: :bullet

  defp item_para(%{lines: [first | rest], marker: {_, text, _}}, m),
    do: Doc.lines_para(join([%{first | text: text} | rest], m))

  # Some PDFs give an Indic vowel sign that is drawn before its consonant in
  # the order it is drawn (e.g. Tamil "ை" then "ர"). In Unicode the sign
  # comes after the consonant, and a sign never follows anything but one, so
  # a sign that does not is moved back behind the consonant after it.
  @prefix_signs [
    {"\u0B95-\u0BB9", "\u0BCD", "\u0BC6\u0BC7\u0BC8"},
    {"\u0915-\u0939\u0958-\u095F", "\u094D", "\u093F"},
    {"\u0995-\u09B9\u09DC-\u09DF", "\u09CD", "\u09BF\u09C7\u09C8"},
    {"\u0D15-\u0D3A", "\u0D4D", "\u0D46\u0D47\u0D48"}
  ]

  defp logical_order(text) do
    @prefix_signs
    |> Enum.reduce(text, fn {consonants, virama, signs}, text ->
      Regex.replace(
        ~r/(?<![#{consonants}])([#{signs}])((?:[#{consonants}]#{virama})*[#{consonants}])/u,
        text,
        "\\2\\1"
      )
    end)
    |> :unicode.characters_to_nfc_binary()
  end

  # A heading at the start (the first level 1 heading among the first
  # three blocks, or a first heading of any level) is the title, and is not
  # repeated in the note unless it is all the PDF has. Otherwise the file
  # name is the title.
  defp title(blocks, filename) do
    first = Enum.take(blocks, 3)

    at =
      Enum.find_index(first, &match?(%{"type" => "heading", "attrs" => %{"level" => 1}}, &1)) ||
        if(match?([%{"type" => "heading"} | _], first), do: 0)

    with at when at != nil <- at,
         text when text != "" <- blocks |> Enum.at(at) |> heading_text() do
      rest = List.delete_at(blocks, at)
      {String.slice(text, 0, 200), if(rest == [], do: blocks, else: rest)}
    else
      _ -> {Path.rootname(filename), blocks}
    end
  end

  defp heading_text(%{"content" => content}),
    do: content |> Enum.map_join(&(&1["text"] || "")) |> String.trim()

  defp heading_text(_block), do: ""
end
