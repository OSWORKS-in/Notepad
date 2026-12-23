defmodule Notepad.Import.Word do
  @moduledoc false
  # Reads a Word file (.docx) into a note: headings, alignment, indents,
  # bullet, numbered and checklist items, quotes, code, tables, pictures,
  # and bold, italic, underlined and struck-through text.
  #
  # OSNotepad's own Word export is recognised by its styles: the Title
  # paragraph becomes the note's title, and the amount is read back from the
  # grey details line under it.
  #
  # Files from other programs are tidied as they come in: numbers go on
  # counting the way Word counts them, runs of empty paragraphs become one,
  # and indents and tabs are kept small.

  alias Notepad.Import.{Doc, Xml}

  @document "word/document.xml"
  # Indent steps in twips: OSNotepad's own export uses 0.75 cm, other
  # programs mostly 1.27 cm (0.5 inch).
  @own_step 425
  @step 720
  @max_indent 3
  @max_level 5
  @skip ~w(mc:Fallback w:txbxContent w:del w:moveFrom w:instrText)
  @mono ["consolas", "courier", "courier new", "menlo", "monaco", "noto sans mono"] ++
          ["dejavu sans mono", "liberation mono", "lucida console", "source code pro"]

  @type read :: (String.t() -> {:ok, binary()} | term())

  @doc "All the text in the document's body, for the restore fingerprint."
  @spec text(read()) :: String.t()
  def text(read) do
    with {:ok, xml} <- read.(@document),
         {:ok, {_, _, acc}} <- Xml.parse(xml, &text_event/2, {0, false, []}) do
      IO.iodata_to_binary(acc)
    else
      _ -> ""
    end
  end

  defp text_event({:start, _, _}, {skip, t, acc}) when skip > 0, do: {skip + 1, t, acc}
  defp text_event({:start, name, _}, {0, t, acc}) when name in @skip, do: {1, t, acc}
  defp text_event({:start, "w:t", _}, {0, _, acc}), do: {0, true, acc}
  defp text_event({:end, _}, {skip, t, acc}) when skip > 0, do: {skip - 1, t, acc}
  defp text_event({:end, "w:t"}, {0, _, acc}), do: {0, false, acc}
  defp text_event({:text, text}, {0, true, acc}), do: {0, true, [acc | text]}
  defp text_event(_event, state), do: state

  @doc """
  Converts the document. Returns the title, amount, blocks and the pictures
  the blocks point at (`import:<key>`).
  """
  @spec convert(read(), String.t()) :: {:ok, map()} | {:error, atom()}
  def convert(read, filename) do
    with {:ok, xml} <- read.(@document),
         {:ok, state} <- Xml.parse(xml, &event/2, new_state()) do
      styles = styles(read)
      own? = Map.has_key?(styles, "NoteMeta")

      ctx = %{
        styles: styles,
        numbering: numbering(read),
        step: if(own?, do: @own_step, else: @step),
        max_indent: if(own?, do: 6, else: @max_indent)
      }

      records = state.body |> Enum.reverse() |> number(ctx)
      {title, amount, records} = head(records, ctx)
      blocks = group(records, ctx)
      {title, blocks} = if title, do: {title, blocks}, else: lead_heading(blocks)
      title = title || Path.rootname(filename)

      {:ok,
       %{
         title: title,
         amount_paise: amount,
         blocks: blocks,
         images: images(blocks, read)
       }}
    else
      {:error, :bad_xml} -> {:error, :bad_xml}
      _ -> {:error, :not_word}
    end
  end

  defp new_state do
    %{
      skip: 0,
      body: [],
      p: nil,
      ppr: false,
      rpr: nil,
      marks: [],
      t: nil,
      alt: nil,
      depth: 0,
      rows: [],
      row: nil,
      cell: [],
      span: 1
    }
  end

  defp event({:start, _, _}, %{skip: skip} = s) when skip > 0, do: %{s | skip: skip + 1}
  defp event({:end, _}, %{skip: skip} = s) when skip > 0, do: %{s | skip: skip - 1}
  defp event({:start, name, _}, s) when name in @skip, do: %{s | skip: 1}

  defp event({:start, "w:p", _}, s) do
    p = %{style: nil, jc: nil, ind: 0, num: nil, outline: nil, border: false, inlines: []}
    %{s | p: Map.merge(p, %{count: nil, label: nil, plain: true})}
  end

  defp event({:end, "w:p"}, %{p: p} = s) when p != nil,
    do: push(%{s | p: nil}, {:para, %{p | inlines: Enum.reverse(p.inlines)}})

  defp event({:start, "w:pPr", _}, s), do: %{s | ppr: true}
  defp event({:end, "w:pPr"}, s), do: %{s | ppr: false}

  defp event({:start, "w:rPr", _}, s), do: %{s | rpr: if(s.ppr, do: :para, else: :run)}
  defp event({:end, "w:rPr"}, s), do: %{s | rpr: nil}

  defp event({:start, name, attrs}, %{p: p, ppr: true, rpr: nil} = s) when p != nil do
    p =
      case name do
        "w:pStyle" -> %{p | style: attrs["w:val"]}
        "w:jc" -> %{p | jc: attrs["w:val"]}
        "w:ind" -> %{p | ind: twips(attrs["w:left"] || attrs["w:start"])}
        "w:ilvl" -> %{p | num: {elem(p.num || {nil, 0}, 0), int(attrs["w:val"], 0)}}
        "w:numId" -> %{p | num: {attrs["w:val"], elem(p.num || {nil, 0}, 1)}}
        "w:outlineLvl" -> %{p | outline: int(attrs["w:val"], nil)}
        "w:pBdr" -> %{p | border: true}
        _ -> p
      end

    %{s | p: p}
  end

  defp event({:start, "w:r", _}, s), do: %{s | marks: []}

  defp event({:start, name, attrs}, %{rpr: :run} = s) do
    mark =
      case name do
        "w:b" -> on?(attrs) && "bold"
        "w:i" -> on?(attrs) && "italic"
        "w:u" -> attrs["w:val"] not in ["none", "0", "false"] && "underline"
        "w:strike" -> on?(attrs) && "strike"
        "w:dstrike" -> on?(attrs) && "strike"
        "w:rFonts" -> mono?(attrs["w:ascii"] || attrs["w:hAnsi"]) && "code"
        _ -> nil
      end

    if mark && mark not in s.marks, do: %{s | marks: s.marks ++ [mark]}, else: s
  end

  defp event({:start, "w:t", _}, %{p: p} = s) when p != nil, do: %{s | t: []}
  defp event({:text, text}, %{t: t} = s) when t != nil, do: %{s | t: [t | text]}

  defp event({:end, "w:t"}, %{t: t} = s) when t != nil,
    do: inline(%{s | t: nil}, {:text, IO.iodata_to_binary(t), s.marks})

  defp event({:start, "w:tab", _}, %{ppr: false} = s), do: inline(s, {:text, "\t", s.marks})

  defp event({:start, "w:br", attrs}, s) do
    if attrs["w:type"] in ["page", "column"], do: s, else: inline(s, :br)
  end

  defp event({:start, "w:cr", _}, s), do: inline(s, :br)
  defp event({:start, "wp:docPr", attrs}, s), do: %{s | alt: attrs["descr"] || attrs["title"]}
  defp event({:start, "a:blip", %{"r:embed" => id}}, s), do: inline(s, {:image, id, s.alt})
  defp event({:start, "v:imagedata", %{"r:id" => id}}, s), do: inline(s, {:image, id, s.alt})

  defp event({:start, "w:tbl", _}, %{depth: 0} = s), do: %{s | depth: 1, rows: []}
  defp event({:start, "w:tbl", _}, s), do: %{s | depth: s.depth + 1}
  defp event({:start, "w:tr", _}, %{depth: 1} = s), do: %{s | row: %{header: false, cells: []}}

  defp event({:start, "w:tblHeader", attrs}, %{depth: 1, row: row} = s) when row != nil,
    do: %{s | row: %{row | header: on?(attrs)}}

  defp event({:start, "w:tc", _}, %{depth: 1} = s), do: %{s | cell: [], span: 1}

  defp event({:start, "w:gridSpan", attrs}, %{depth: 1} = s),
    do: %{s | span: int(attrs["w:val"], 1)}

  defp event({:end, "w:tc"}, %{depth: 1, row: row} = s) when row != nil do
    cells = [Enum.reverse(s.cell) | List.duplicate([], min(s.span, 50) - 1)]
    %{s | row: %{row | cells: row.cells ++ cells}, cell: []}
  end

  defp event({:end, "w:tr"}, %{depth: 1, row: row} = s) when row != nil,
    do: %{s | rows: [row | s.rows], row: nil}

  defp event({:end, "w:tbl"}, %{depth: 1} = s),
    do: %{s | depth: 0, body: [{:table, Enum.reverse(s.rows)} | s.body], rows: []}

  defp event({:end, "w:tbl"}, s), do: %{s | depth: max(s.depth - 1, 0)}

  defp event(_event, s), do: s

  defp inline(%{p: nil} = s, _item), do: s
  defp inline(%{p: p} = s, item), do: %{s | p: %{p | inlines: [item | p.inlines]}}

  defp push(%{depth: 0} = s, record), do: %{s | body: [record | s.body]}
  defp push(s, record), do: %{s | cell: [record | s.cell]}

  defp on?(attrs), do: attrs["w:val"] not in ["0", "false", "off"]
  defp mono?(nil), do: false
  defp mono?(font), do: String.downcase(font) in @mono

  defp twips(nil), do: 0
  defp twips(value), do: int(value, 0)

  defp int(nil, default), do: default

  defp int(value, default) do
    case Integer.parse(value) do
      {n, _} -> n
      :error -> default
    end
  end

  defp styles(read) do
    with {:ok, xml} <- read.("word/styles.xml"),
         {:ok, {styles, _}} <- Xml.parse(xml, &style_event/2, {%{}, nil}) do
      styles
    else
      _ -> %{}
    end
  end

  defp style_event({:start, "w:style", attrs}, {styles, _}),
    do: {styles, %{id: attrs["w:styleId"], name: nil, based: nil, outline: nil, num: nil}}

  defp style_event({:start, _, _}, {_, nil} = acc), do: acc

  defp style_event({:start, name, attrs}, {styles, cur}) do
    cur =
      case name do
        "w:name" -> %{cur | name: attrs["w:val"]}
        "w:basedOn" -> %{cur | based: attrs["w:val"]}
        "w:outlineLvl" -> %{cur | outline: int(attrs["w:val"], nil)}
        "w:numId" -> %{cur | num: {attrs["w:val"], elem(cur.num || {nil, 0}, 1)}}
        "w:ilvl" -> %{cur | num: {elem(cur.num || {nil, 0}, 0), int(attrs["w:val"], 0)}}
        _ -> cur
      end

    {styles, cur}
  end

  defp style_event({:end, "w:style"}, {styles, %{id: id} = cur}) when is_binary(id),
    do: {Map.put(styles, id, cur), nil}

  defp style_event({:end, "w:style"}, {styles, _}), do: {styles, nil}
  defp style_event(_event, acc), do: acc

  # A style's value, looking through the styles it is based on.
  defp style_value(styles, id, key, hops \\ 0)
  defp style_value(_styles, nil, _key, _hops), do: nil
  defp style_value(_styles, _id, _key, 10), do: nil

  defp style_value(styles, id, key, hops) do
    case styles[id] do
      nil -> nil
      style -> Map.get(style, key) || style_value(styles, style.based, key, hops + 1)
    end
  end

  defp numbering(read) do
    with {:ok, xml} <- read.("word/numbering.xml"),
         {:ok, acc} <- Xml.parse(xml, &num_event/2, %{abs: %{}, nums: %{}, cur: nil, lvl: nil}) do
      acc
    else
      _ -> %{abs: %{}, nums: %{}}
    end
  end

  defp num_event({:start, "w:abstractNum", a}, acc),
    do: %{acc | cur: {:abs, a["w:abstractNumId"]}, lvl: nil}

  defp num_event({:start, "w:num", a}, acc),
    do: %{
      acc
      | cur: {:num, a["w:numId"]},
        lvl: nil,
        nums: Map.put(acc.nums, a["w:numId"], %{abs: nil, starts: %{}})
    }

  defp num_event({:start, name, a}, %{cur: {:abs, id}} = acc) do
    case name do
      "w:lvl" ->
        %{acc | lvl: int(a["w:ilvl"], 0)}

      "w:start" when acc.lvl != nil ->
        update_lvl(acc, id, :start, int(a["w:val"], 1))

      "w:numFmt" when acc.lvl != nil ->
        update_lvl(acc, id, :fmt, a["w:val"])

      "w:lvlText" when acc.lvl != nil ->
        update_lvl(acc, id, :text, a["w:val"])

      _ ->
        acc
    end
  end

  defp num_event({:start, name, a}, %{cur: {:num, id}} = acc) do
    case name do
      "w:abstractNumId" -> put_in(acc, [:nums, id, :abs], a["w:val"])
      "w:lvlOverride" -> %{acc | lvl: int(a["w:ilvl"], 0)}
      "w:startOverride" -> put_in(acc, [:nums, id, :starts, acc.lvl || 0], int(a["w:val"], 1))
      _ -> acc
    end
  end

  defp num_event({:end, name}, acc) when name in ["w:abstractNum", "w:num"], do: %{acc | cur: nil}
  defp num_event(_event, acc), do: acc

  defp update_lvl(acc, id, key, value) do
    levels = Map.get(acc.abs, id, %{})
    lvl = Map.get(levels, acc.lvl, %{fmt: nil, start: 1, text: nil})
    %{acc | abs: Map.put(acc.abs, id, Map.put(levels, acc.lvl, Map.put(lvl, key, value)))}
  end

  # :bullet, {:ordered, start}, or nil when the numbering shows nothing.
  defp list_kind(numbering, num_id, level) do
    num = numbering.nums[num_id]
    lvl = num && get_in(numbering.abs, [num.abs, level])

    case lvl && lvl.fmt do
      "bullet" -> :bullet
      "none" -> nil
      nil -> :bullet
      _ -> {:ordered, Map.get(num.starts, level) || lvl.start || 1}
    end
  end

  # Word counts numbered paragraphs through the whole document, so a list
  # broken by other paragraphs goes on 1, 2, 3. Numberings that restart
  # (a startOverride) count on their own; the others count with every
  # numbering of the same kind. A paragraph at one level starts the deeper
  # levels again. Each numbered paragraph gets its number (`count`), the
  # number as Word shows it (`label`, e.g. "1.2" or "(a)"), and whether an
  # OSNotepad list can show it as it is (`plain`).
  defp number(records, ctx) do
    {records, _} = Enum.map_reduce(records, %{}, &number_record(&1, &2, ctx))
    records
  end

  defp number_record({:table, rows}, counters, ctx) do
    {rows, counters} =
      Enum.map_reduce(rows, counters, fn row, counters ->
        {cells, counters} =
          Enum.map_reduce(row.cells, counters, fn cell, counters ->
            Enum.map_reduce(cell, counters, &number_record(&1, &2, ctx))
          end)

        {%{row | cells: cells}, counters}
      end)

    {{:table, rows}, counters}
  end

  defp number_record({:para, p} = record, counters, ctx) do
    {num_id, level} = p.num || style_value(ctx.styles, p.style, :num) || {nil, 0}
    num = ctx.numbering.nums[num_id]
    levels = (num && Map.get(ctx.numbering.abs, num.abs)) || %{}
    lvl = levels[level]

    if lvl == nil or lvl.fmt == "none" do
      {record, counters}
    else
      key = if num.starts == %{}, do: {:abs, num.abs}, else: {:num, num_id}
      counts = counters |> Map.get(key, %{}) |> Map.reject(fn {l, _} -> l > level end)

      if lvl.fmt in [nil, "bullet"] do
        {record, Map.put(counters, key, counts)}
      else
        n = (counts[level] || first_number(num, lvl, level) - 1) + 1
        counts = Map.put(counts, level, n)
        text = lvl.text || "%#{level + 1}."

        label =
          Regex.replace(~r/%([1-9])/, text, fn _, digit ->
            at = String.to_integer(digit) - 1
            at_lvl = levels[at] || %{fmt: "decimal", start: 1}
            format_number(counts[at] || first_number(num, at_lvl, at), at_lvl.fmt)
          end)

        p = %{p | count: n, label: String.trim(label), plain: plain_number?(text, lvl.fmt, level)}
        {{:para, p}, Map.put(counters, key, counts)}
      end
    end
  end

  defp number_record(record, counters, _ctx), do: {record, counters}

  defp first_number(num, lvl, level), do: Map.get(num.starts, level) || lvl.start || 1

  # Whether an OSNotepad list shows the number as Word does: "1." at the top,
  # "a." or "i." further in. Anything else ("1.2", "(a)", "Article 3") is
  # written out in front of the paragraph instead.
  defp plain_number?(text, fmt, level) do
    Regex.match?(~r/\A%#{level + 1}[.)]?\z/, text) and
      (fmt == "decimal" or (level > 0 and fmt in ["lowerLetter", "lowerRoman"]))
  end

  defp format_number(n, "lowerLetter"), do: letters(n)
  defp format_number(n, "upperLetter"), do: String.upcase(letters(n))
  defp format_number(n, "lowerRoman"), do: String.downcase(roman(n))
  defp format_number(n, "upperRoman"), do: roman(n)
  defp format_number(n, "decimalZero") when n < 10, do: "0#{n}"
  defp format_number(n, _fmt), do: Integer.to_string(n)

  # a … z, then aa … zz, as Word does.
  defp letters(n) when n < 1, do: Integer.to_string(n)
  defp letters(n), do: String.duplicate(<<?a + rem(n - 1, 26)>>, div(n - 1, 26) + 1)

  @romans [{1000, "M"}, {900, "CM"}, {500, "D"}, {400, "CD"}, {100, "C"}, {90, "XC"}] ++
            [{50, "L"}, {40, "XL"}, {10, "X"}, {9, "IX"}, {5, "V"}, {4, "IV"}, {1, "I"}]

  defp roman(n) when n < 1 or n > 3999, do: Integer.to_string(n)

  defp roman(n) do
    {text, 0} =
      Enum.reduce(@romans, {"", n}, fn {value, digits}, {text, left} ->
        {text <> String.duplicate(digits, div(left, value)), rem(left, value)}
      end)

    text
  end

  # The title paragraph and the details line of OSNotepad's own export.
  defp head(records, ctx) do
    {title, amount, kept, _prev} =
      Enum.reduce(records, {nil, nil, [], nil}, fn record, {title, amount, kept, prev} ->
        case kind(record, ctx) do
          :title when title == nil -> {plain(record), amount, kept, :title}
          :meta -> {title, amount || amount_in(plain(record)), kept, :meta}
          :rule when prev == :meta -> {title, amount, kept, nil}
          _ -> {title, amount, [record | kept], nil}
        end
      end)

    {blank_to_nil(title), amount, Enum.reverse(kept)}
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(text) do
    case String.trim(text) do
      "" -> nil
      text -> String.slice(text, 0, 200)
    end
  end

  defp amount_in(text) do
    with [_, digits] <- Regex.run(~r/Amount\s*₹\s*([\d,]+(?:\.\d{1,2})?)/u, text),
         {:ok, paise} <- Notepad.Money.parse(digits) do
      paise
    else
      _ -> nil
    end
  end

  defp kind({:table, _}, _ctx), do: :table

  defp kind({:para, p}, ctx) do
    styles = ctx.styles
    id = p.style
    name = String.downcase(style_value(styles, id, :name) || id || "")
    outline = p.outline || style_value(styles, id, :outline)
    {num_id, level} = p.num || style_value(styles, id, :num) || {nil, 0}

    list =
      case num_id not in [nil, "0"] && list_kind(ctx.numbering, num_id, level) do
        {:ordered, start} -> {:ordered, p.count || start}
        other -> other
      end

    text = plain({:para, p})

    cond do
      id == "Title" or name == "title" -> :title
      id == "NoteMeta" or name == "note details" -> :meta
      h = heading_level(id, name, outline) -> {:heading, h}
      id in ["Quote", "IntenseQuote"] or name in ["quote", "intense quote"] -> :quote
      id == "Code" or name in ["code", "html preformatted", "source code"] -> :code
      match?({:ordered, _}, list) and not p.plain -> {:numbered, min(level, @max_indent)}
      list -> {:list, list, min(level, @max_level), num_id}
      box = task(text) -> {:task, box, steps(p.ind, ctx) - 1}
      p.border and String.trim(text) == "" and not image?(p) -> :rule
      true -> :para
    end
  end

  defp heading_level(id, name, outline) do
    cond do
      match = Regex.run(~r/\Aheading\s*(\d)\z/, name) -> String.to_integer(Enum.at(match, 1))
      match = Regex.run(~r/\AHeading(\d)\z/, id || "") -> String.to_integer(Enum.at(match, 1))
      is_integer(outline) and outline in 0..8 -> outline + 1
      true -> nil
    end
  end

  defp task("☐ " <> _), do: :open
  defp task("☑ " <> _), do: :done
  defp task(_), do: nil

  defp image?(p), do: Enum.any?(p.inlines, &match?({:image, _, _}, &1))

  defp steps(twips, ctx), do: twips |> Kernel./(ctx.step) |> round() |> max(0)

  defp plain({:para, p}) do
    Enum.map_join(p.inlines, fn
      {:text, text, _} -> text
      :br -> "\n"
      _ -> ""
    end)
  end

  defp group(records, ctx) do
    records
    |> Enum.map(&{kind(&1, ctx), &1})
    |> drop_blank_lines()
    |> Enum.chunk_by(fn {kind, _} -> run(kind) end)
    |> Enum.flat_map(&run_blocks(&1, ctx))
  end

  # Empty paragraphs used for spacing: one at most between two blocks, none
  # at the start or the end, and none straight after a heading, which has
  # its own space.
  defp drop_blank_lines(items) do
    items
    |> Enum.reduce([], fn item, acc ->
      cond do
        not blank?(item) -> [item | acc]
        acc == [] -> acc
        blank?(hd(acc)) or heading?(hd(acc)) -> acc
        true -> [item | acc]
      end
    end)
    |> Enum.drop_while(&blank?/1)
    |> Enum.reverse()
  end

  defp blank?({:para, {:para, p} = record}),
    do: String.trim(plain(record)) == "" and not image?(p)

  defp blank?(_item), do: false

  defp heading?({{:heading, _}, _}), do: true
  defp heading?({:title, _}), do: true
  defp heading?(_item), do: false

  defp run(:code), do: :code
  defp run(:quote), do: :quote
  defp run({:list, _, _, _}), do: :list
  defp run({:task, _, _}), do: :list
  defp run(_kind), do: make_ref()

  defp run_blocks([{:code, _} | _] = run, _ctx),
    do: [Doc.code(Enum.map(run, fn {_, record} -> plain(record) end))]

  defp run_blocks([{:quote, _} | _] = run, ctx) do
    paras =
      Enum.flat_map(run, fn {_, {:para, p}} -> paragraph(p, indent: steps(p.ind, ctx) - 1) end)

    [Doc.quote(paras)]
  end

  defp run_blocks([{{:list, _, _, _}, _} | _] = run, _ctx), do: lists(run)
  defp run_blocks([{{:task, _, _}, _} | _] = run, _ctx), do: lists(run)
  defp run_blocks([{:table, {:table, rows}}], ctx), do: [table(rows, ctx)]
  defp run_blocks([{:rule, _}], _ctx), do: [Doc.rule()]

  defp run_blocks([{:title, {:para, p}}], _ctx),
    do: [Doc.heading(1, inlines(p.inlines), align(p))]

  defp run_blocks([{{:heading, level}, {:para, p}}], _ctx) do
    {texts, images} = split_images(numbered(p))
    [Doc.heading(level, inlines(texts), align(p)) | images]
  end

  # A number an OSNotepad list cannot show ("1.2", "(a)") is written out in
  # front of the paragraph, which is indented by its level.
  defp run_blocks([{{:numbered, level}, {:para, p}}], _ctx),
    do: paragraph(%{p | inlines: numbered(p)}, indent: level)

  defp run_blocks([{_, {:para, p}}], ctx) do
    {tabs, inlines} = leading_tabs(p.inlines)
    indent = min(steps(p.ind, ctx) + tabs, ctx.max_indent)
    paragraph(%{p | inlines: inlines}, indent: indent)
  end

  defp numbered(%{label: label, inlines: inlines}) when label not in [nil, ""],
    do: [{:text, label <> " ", []} | inlines]

  defp numbered(p), do: p.inlines

  # Tabs at the start of a paragraph indent it, one step a tab.
  defp leading_tabs(inlines) do
    case Enum.split_while(inlines, &blank_text?/1) do
      {_lead, []} ->
        {0, inlines}

      {lead, rest} ->
        {Enum.sum_by(lead, fn {:text, t, _} -> length(String.split(t, "\t")) - 1 end), rest}
    end
  end

  defp blank_text?({:text, text, _}), do: String.trim(text) == ""
  defp blank_text?(_inline), do: false

  # A paragraph, with any pictures in it as their own blocks.
  defp paragraph(p, extra) do
    attrs = Keyword.merge([align: align(p)[:align]], extra)

    p.inlines
    |> Enum.chunk_by(&match?({:image, _, _}, &1))
    |> Enum.flat_map(fn
      [{:image, _, _} | _] = images -> for {:image, id, alt} <- images, do: Doc.image(id, alt)
      inlines -> [Doc.para(inlines(inlines), Map.new(attrs))]
    end)
    |> case do
      [] -> [Doc.para([], Map.new(attrs))]
      blocks -> blocks
    end
  end

  defp split_images(inlines) do
    {images, texts} = Enum.split_with(inlines, &match?({:image, _, _}, &1))
    {texts, for({:image, id, alt} <- images, do: Doc.image(id, alt))}
  end

  defp align(p) do
    case p.jc do
      "center" -> %{align: "center"}
      a when a in ["right", "end"] -> %{align: "right"}
      a when a in ["both", "distribute"] -> %{align: "justify"}
      _ -> %{}
    end
  end

  # Text runs as text nodes, joining neighbours with the same formatting. A
  # run of tabs inside a line becomes one.
  defp inlines(items) do
    items
    |> Enum.flat_map(fn
      {:text, "", _} -> []
      {:text, text, marks} -> [{:text, text, marks}]
      :br -> [:br]
      _ -> []
    end)
    |> Enum.chunk_while(
      nil,
      fn
        {:text, t, m}, {:text, acc, m} -> {:cont, {:text, acc <> t, m}}
        item, nil -> {:cont, item}
        item, acc -> {:cont, acc, item}
      end,
      fn
        nil -> {:cont, nil}
        acc -> {:cont, acc, nil}
      end
    )
    |> Enum.map(fn
      {:text, text, marks} -> Doc.text(Regex.replace(~r/\t(?: *\t)+/, text, "\t"), marks)
      :br -> %{"type" => "hardBreak"}
    end)
  end

  # List items, nested by level; neighbours of the same kind share a list.
  defp lists([]), do: []

  defp lists(items) do
    items
    |> tree()
    |> Enum.chunk_by(fn {{kind, _}, _} -> list_key(kind) end)
    |> Enum.map(fn [{{kind, _}, _} | _] = chunk ->
      entries =
        for {{kind, {:para, p}}, children} <- chunk do
          {item_blocks(kind, p) ++ lists(children), match?({:task, :done, _}, kind)}
        end

      case kind do
        {:task, _, _} -> Doc.list(:task, entries)
        {:list, :bullet, _, _} -> Doc.list(:bullet, entries)
        {:list, {:ordered, start}, _, _} -> Doc.list(:ordered, entries, start)
      end
    end)
  end

  defp tree([]), do: []

  defp tree([{kind, _} = first | rest]) do
    level = level(kind)
    {children, rest} = Enum.split_while(rest, fn {k, _} -> level(k) > level end)
    [{first, children} | tree(rest)]
  end

  defp level({:list, _, level, _}), do: level
  defp level({:task, _, level}), do: min(max(level, 0), @max_level)

  defp list_key({:task, _, _}), do: :task
  defp list_key({:list, :bullet, _, _}), do: :bullet
  defp list_key({:list, {:ordered, _}, _, num_id}), do: {:ordered, num_id}

  defp item_blocks({:task, _, _}, p) do
    inlines =
      case p.inlines do
        [{:text, "☐ " <> rest, m} | more] -> [{:text, rest, m} | more]
        [{:text, "☑ " <> rest, m} | more] -> [{:text, rest, m} | more]
        other -> other
      end

    paragraph(%{p | inlines: inlines}, [])
  end

  defp item_blocks(_kind, p), do: paragraph(p, [])

  defp table(rows, ctx) do
    rows
    |> Enum.with_index()
    |> Enum.map(fn {row, i} ->
      cells = Enum.map(row.cells, &group(&1, ctx))
      {cells, row.header or (i == 0 and length(rows) > 1 and all_bold?(row.cells))}
    end)
    |> Doc.table()
  end

  defp all_bold?(cells) do
    texts =
      for cell <- cells,
          {:para, p} <- cell,
          {:text, text, marks} <- p.inlines,
          String.trim(text) != "",
          do: "bold" in marks

    texts != [] and Enum.all?(texts) and Enum.all?(cells, &(&1 != []))
  end

  # A document that opens with a heading is titled by it, and the heading is
  # not repeated in the note, unless it is all the document has.
  defp lead_heading([%{"type" => "heading", "content" => content} | [_ | _] = rest] = blocks) do
    case content |> Enum.map_join(&(&1["text"] || "")) |> blank_to_nil() do
      nil -> {nil, blocks}
      text -> {String.slice(text, 0, 200), rest}
    end
  end

  defp lead_heading(blocks), do: {nil, blocks}

  # The pictures the blocks point at, read from the file.
  defp images(blocks, read) do
    rels = Xml.rels(ok(read.("word/_rels/document.xml.rels")))

    blocks
    |> image_keys([])
    |> Enum.uniq()
    |> Enum.flat_map(fn key ->
      with target when is_binary(target) <- rels[key],
           path = Xml.resolve(target, "word"),
           {:ok, data} <- read.(path) do
        [%{key: key, filename: Path.basename(path), data: data}]
      else
        _ -> []
      end
    end)
  end

  defp ok({:ok, value}), do: value
  defp ok(_), do: nil

  @doc false
  def image_keys(%{"type" => "image", "attrs" => %{"src" => "import:" <> key}}, acc),
    do: [key | acc]

  def image_keys(%{"content" => list}, acc) when is_list(list), do: image_keys(list, acc)
  def image_keys(list, acc) when is_list(list), do: Enum.reduce(list, acc, &image_keys/2)
  def image_keys(_node, acc), do: acc
end
