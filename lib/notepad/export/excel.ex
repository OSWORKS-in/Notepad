defmodule Notepad.Export.Excel do
  @moduledoc false
  # Excel (.xlsx): one note on one sheet named after it, laid out like the
  # note. Written by hand as Office Open XML, so no extra library is needed.
  #
  #   * the details first: a bold, shaded label in column A and the value
  #     beside it; the amount as a number in rupees and the dates as real
  #     dates (local time), so they sort and add up;
  #   * then the content, one row per paragraph, heading, list item or code
  #     line, spread across the sheet, wrapped, keeping its alignment;
  #   * a table's rows as rows of cells, with borders and a bold header;
  #   * text as inline strings, which Excel never runs as a formula, cut at
  #     Excel's 32,767 characters a cell.
  #
  # Excel does not size merged rows to their text, so each row's height is
  # worked out here from its length.

  alias Notepad.LocalTime
  alias Notepad.Export.{Item, Restore, Rows, Xml}

  @cell_max 32_767
  @continued "… (continued in OSNotepad)"
  @max_lines 27
  @sheet_width 96
  @indent "    "

  # Cell styles, by their index in cellXfs (see styles/0).
  @s_label 1
  @s_value 2
  @s_title 3
  @s_amount 4
  @s_date 5
  @s_th 6
  @s_td 7
  @s_code 8
  @s_picture 9
  @s_aligned 10
  @kinds [:plain, :quote, 1, 2, 3]
  @aligns ["left", "center", "right", "justify"]

  # Points per line, and how much wider than body text the letters are.
  @line %{1 => 22, 2 => 20, 3 => 17, plain: 15, code: 14, picture: 15}
  @scale %{1 => 1.45, 2 => 1.27, 3 => 1.1, plain: 1.0, code: 1.1, picture: 1.0}

  @doc "The note as an .xlsx file, with its restore data."
  @spec render(Item.t()) :: binary()
  def render(%Item{} = item) do
    content = Rows.content(item.doc)
    widths = widths(content)
    last = col(length(widths))
    ctx = %{widths: widths, last: last, total: Enum.sum(widths)}

    {details, r} =
      Enum.map_reduce(Rows.details(item), 1, fn detail, r -> {detail(detail, r, ctx), r + 1} end)

    {body, r} = Enum.flat_map_reduce(content, r + 1, &content_rows(&1, &2, ctx))

    [
      {"[Content_Types].xml", content_types()},
      {"_rels/.rels", root_rels()},
      {"docProps/core.xml", core(item)},
      {"xl/workbook.xml", workbook(sheet_name(Item.title(item)))},
      {"xl/_rels/workbook.xml.rels", workbook_rels()},
      {"xl/styles.xml", styles()},
      {"xl/worksheets/sheet1.xml", sheet(details ++ body, widths, "A1:#{last}#{max(r - 1, 1)}")}
    ]
    |> Restore.attach(:xlsx, item)
    |> Xml.package()
  end

  defp detail({label, value}, r, ctx) do
    {value_cell, height} =
      case value do
        {:amount, nil} -> {blank("B", r, @s_amount), ""}
        {:amount, paise} -> {amount(r, paise), ""}
        {:date, nil} -> {blank("B", r, @s_date), ""}
        {:date, utc} -> {date(r, utc), ""}
        text -> text_value(text || "", r, label, ctx)
      end

    {[~s(<row r="#{r}"#{height}>), text("A", r, label, @s_label), value_cell, "</row>"],
     merge("B", ctx.last, r)}
  end

  defp text_value(text, r, label, ctx) do
    {style, per} = if label == "Title", do: {@s_title, 18}, else: {@s_value, 15}
    text = fit(Xml.clean(text))
    {text("B", r, text, style), height(lines(text, ctx.total - hd(ctx.widths)), per)}
  end

  defp content_rows(:blank, r, _ctx), do: {[], r + 1}

  defp content_rows({:heading, level, text, align}, r, ctx),
    do: {[line_row(text, aligned(level, align), level, r, ctx)], r + 1}

  defp content_rows({:text, text, opts}, r, ctx) do
    text = if opts.align in ["left", "justify"], do: indent(text, opts.indent), else: text

    {style, kind} =
      case opts.style do
        :code -> {@s_code, :code}
        :picture -> {@s_picture, :picture}
        kind -> {aligned(kind, opts.align), :plain}
      end

    {[line_row(text, style, kind, r, ctx)], r + 1}
  end

  defp content_rows({:table, rows}, r, ctx) do
    count = length(ctx.widths)

    Enum.map_reduce(rows, r, fn {cells, header?}, r ->
      cells = cells |> Enum.map(&fit(Xml.clean(&1))) |> pad(count)
      style = if header?, do: @s_th, else: @s_td

      lines =
        cells
        |> Enum.zip(ctx.widths)
        |> Enum.map(fn {text, width} -> lines(text, width) end)
        |> Enum.max()

      xml = [
        ~s(<row r="#{r}"#{height(lines, 15)}>),
        for({text, i} <- Enum.with_index(cells, 1), do: text(col(i), r, text, style)),
        "</row>"
      ]

      {{xml, []}, r + 1}
    end)
  end

  # One line of the note spread across the sheet.
  defp line_row(text, style, kind, r, ctx) do
    text = fit(Xml.clean(text))
    height = height(lines(text, ctx.total / @scale[kind]), @line[kind])
    {[~s(<row r="#{r}"#{height}>), text("A", r, text, style), "</row>"], merge("A", ctx.last, r)}
  end

  defp indent(text, 0), do: text
  defp indent(text, n), do: String.duplicate(@indent, n) <> text

  defp pad(cells, count) when length(cells) >= count, do: Enum.take(cells, count)
  defp pad(cells, count), do: cells ++ List.duplicate("", count - length(cells))

  defp aligned(kind, align) do
    k = Enum.find_index(@kinds, &(&1 == kind)) || 0
    a = Enum.find_index(@aligns, &(&1 == align)) || 0
    @s_aligned + k * length(@aligns) + a
  end

  defp merge(from, from, _r), do: []
  defp merge(from, last, r), do: ["#{from}#{r}:#{last}#{r}"]

  defp height(lines, per) when lines <= 1 and per <= 15, do: ""
  defp height(lines, per), do: ~s( ht="#{min(lines, @max_lines) * per}" customHeight="1")

  # Column widths, in characters: each table column as wide as its longest
  # line (10 to 50), column A wide enough for the labels, and the last
  # column taking up the rest of the page's width.
  defp widths(content) do
    tables = for {:table, rows} <- content, {cells, _} <- rows, do: cells
    count = tables |> Enum.map(&length/1) |> Enum.max(fn -> 0 end) |> max(2)

    widths =
      for i <- 0..(count - 1) do
        tables
        |> Enum.map(fn cells -> cells |> Enum.at(i, "") |> longest_line() end)
        |> Enum.max(fn -> 0 end)
        |> Kernel.+(2)
        |> max(10)
        |> min(50)
      end
      |> List.update_at(0, &max(&1, 14))

    List.update_at(widths, -1, &(&1 + max(@sheet_width - Enum.sum(widths), 0)))
  end

  defp longest_line(text) do
    text |> String.split("\n") |> Enum.map(&String.length/1) |> Enum.max(fn -> 0 end)
  end

  defp col(i) when i <= 26, do: <<?A + i - 1>>
  defp col(i), do: col(div(i - 1, 26)) <> col(rem(i - 1, 26) + 1)

  defp blank(col, r, s), do: ~s(<c r="#{col}#{r}" s="#{s}"/>)

  defp amount(r, paise) do
    rupees = :erlang.float_to_binary(paise / 100, decimals: 2)
    ~s(<c r="B#{r}" s="#{@s_amount}"><v>#{rupees}</v></c>)
  end

  defp date(r, utc) do
    local = LocalTime.to_local(utc)
    {seconds, _} = NaiveDateTime.to_time(local) |> Time.to_seconds_after_midnight()
    days = Date.diff(NaiveDateTime.to_date(local), ~D[1899-12-30])
    serial = :erlang.float_to_binary(days + seconds / 86_400, decimals: 6)
    ~s(<c r="B#{r}" s="#{@s_date}"><v>#{serial}</v></c>)
  end

  defp text(col, r, "", s), do: blank(col, r, s)

  defp text(col, r, value, s) do
    ~s(<c r="#{col}#{r}" s="#{s}" t="inlineStr"><is><t xml:space="preserve">#{Xml.escape(value)}</t></is></c>)
  end

  # Lines a cell needs at about `width` characters a line.
  defp lines("", _width), do: 1

  defp lines(text, width) do
    width = max(trunc(width), 1)

    text
    |> String.split(~r/\r\n|\n|\r/)
    |> Enum.reduce(0, fn line, n -> n + max(1, ceil(String.length(line) / width)) end)
  end

  # Excel counts a cell's characters in UTF-16 units.
  defp fit(text) do
    if utf16_length(text) <= @cell_max, do: text, else: cut(text)
  end

  defp cut(text) do
    budget = @cell_max - utf16_length(@continued)

    {kept, _} =
      text
      |> String.graphemes()
      |> Enum.reduce_while({[], 0}, fn g, {acc, n} ->
        m = n + utf16_length(g)
        if m > budget, do: {:halt, {acc, n}}, else: {:cont, {[g | acc], m}}
      end)

    IO.iodata_to_binary(Enum.reverse(kept)) <> @continued
  end

  defp utf16_length(text),
    do: div(byte_size(:unicode.characters_to_binary(text, :utf8, :utf16)), 2)

  @doc """
  A sheet name Excel accepts: none of `[]:*?/\\`, no quote at either end, at
  most 31 characters, and not "History", which Excel keeps for itself.
  """
  @spec sheet_name(String.t()) :: String.t()
  def sheet_name(title) do
    name =
      title
      |> String.replace(~r{[\[\]:*?/\\]}, " ")
      |> Xml.clean()
      |> String.replace(~r/\s+/u, " ")
      |> String.trim()
      |> String.trim("'")
      |> String.slice(0, 31)
      |> String.trim()

    cond do
      name == "" -> "Note"
      String.downcase(name) == "history" -> "History note"
      true -> name
    end
  end

  defp sheet(rows, widths, dimension) do
    cols =
      for {width, i} <- Enum.with_index(widths, 1) do
        ~s(<col min="#{i}" max="#{i}" width="#{width}" customWidth="1"/>)
      end

    merges = Enum.flat_map(rows, &elem(&1, 1))

    merge_cells =
      if merges == [],
        do: [],
        else: [
          ~s(<mergeCells count="#{length(merges)}">),
          for(ref <- merges, do: ~s(<mergeCell ref="#{ref}"/>)),
          "</mergeCells>"
        ]

    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" ),
      ~s(xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">),
      ~s(<sheetPr><pageSetUpPr fitToPage="1"/></sheetPr>),
      ~s(<dimension ref="#{dimension}"/>),
      ~s(<sheetViews><sheetView workbookViewId="0" showGridLines="0"/></sheetViews>),
      ~s(<sheetFormatPr defaultRowHeight="15"/>),
      "<cols>",
      cols,
      "</cols><sheetData>",
      Enum.map(rows, &elem(&1, 0)),
      "</sheetData>",
      merge_cells,
      ~s(<pageMargins left="0.6" right="0.6" top="0.7" bottom="0.7" header="0.3" footer="0.3"/>),
      ~s(<pageSetup paperSize="9" orientation="portrait" fitToWidth="1" fitToHeight="0"/>),
      ~s(<headerFooter><oddFooter>&amp;L&amp;8Notepad&amp;R&amp;8Page &amp;P of &amp;N</oddFooter></headerFooter>),
      "</worksheet>"
    ]
  end

  defp workbook(name) do
    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" ),
      ~s(xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">),
      ~s(<bookViews><workbookView/></bookViews>),
      ~s(<sheets><sheet name="#{Xml.escape(name)}" sheetId="1" r:id="rId1"/></sheets>),
      ~s(</workbook>)
    ]
  end

  defp workbook_rels do
    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">),
      ~s(<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>),
      ~s(<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>),
      ~s(</Relationships>)
    ]
  end

  # Number formats: 164 rupees, 165 date and time.
  # Fonts: 0 body, 1 bold, 2–4 headings 1–3, 5 code, 6 grey italic, 7 title.
  # Fills: 2 shaded (labels, table headers), 3 code. Border 1: thin all round.
  defp styles do
    xf = fn font, fill, border, num, align ->
      ~s(<xf numFmtId="#{num}" fontId="#{font}" fillId="#{fill}" borderId="#{border}" xfId="0" ) <>
        ~s(applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1">) <>
        ~s(<alignment #{align}/></xf>)
    end

    top = ~s(vertical="top" wrapText="1")
    fonts = %{1 => 2, 2 => 3, 3 => 4, plain: 0, quote: 6}

    xfs =
      [
        ~s(<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>),
        xf.(1, 2, 1, 0, ~s(horizontal="left" #{top})),
        xf.(0, 0, 0, 0, ~s(horizontal="left" #{top})),
        xf.(7, 0, 0, 0, ~s(horizontal="left" #{top})),
        xf.(0, 0, 0, 164, ~s(horizontal="left" vertical="top")),
        xf.(0, 0, 0, 165, ~s(horizontal="left" vertical="top")),
        xf.(1, 2, 1, 0, ~s(horizontal="left" #{top})),
        xf.(0, 0, 1, 0, ~s(horizontal="left" #{top})),
        xf.(5, 3, 0, 0, ~s(horizontal="left" #{top})),
        xf.(6, 0, 0, 0, ~s(horizontal="left" #{top}))
      ] ++
        for kind <- @kinds, align <- @aligns do
          xf.(fonts[kind], 0, 0, 0, ~s(horizontal="#{align}" #{top}))
        end

    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">),
      ~s(<numFmts count="2">),
      # Indian grouping, as OSNotepad shows it: ₹12,34,567.50.
      ~s(<numFmt numFmtId="164" formatCode="[&gt;=10000000]&quot;₹&quot;##\\,##\\,##\\,##0.00;[&gt;=100000]&quot;₹&quot;##\\,##\\,##0.00;&quot;₹&quot;#,##0.00"/>),
      ~s(<numFmt numFmtId="165" formatCode="dd\\ mmm\\ yyyy&quot;, &quot;hh:mm"/>),
      ~s(</numFmts>),
      ~s(<fonts count="8">),
      font(11, ""),
      font(11, "<b/>"),
      font(16, "<b/>"),
      font(14, "<b/>"),
      font(12, "<b/>"),
      ~s(<font><sz val="10"/><color rgb="FF1F2328"/><name val="Consolas"/><family val="3"/></font>),
      ~s(<font><i/><sz val="11"/><color rgb="FF57606A"/><name val="Calibri"/><family val="2"/></font>),
      font(13, "<b/>"),
      ~s(</fonts>),
      ~s(<fills count="4">),
      ~s(<fill><patternFill patternType="none"/></fill>),
      ~s(<fill><patternFill patternType="gray125"/></fill>),
      ~s(<fill><patternFill patternType="solid"><fgColor rgb="FFEEF2F8"/><bgColor indexed="64"/></patternFill></fill>),
      ~s(<fill><patternFill patternType="solid"><fgColor rgb="FFF3F5F8"/><bgColor indexed="64"/></patternFill></fill>),
      ~s(</fills>),
      ~s(<borders count="2">),
      ~s(<border><left/><right/><top/><bottom/><diagonal/></border>),
      ~s(<border>),
      for(
        side <- ~w(left right top bottom),
        do: ~s(<#{side} style="thin"><color rgb="FFB6C0CE"/></#{side}>)
      ),
      ~s(<diagonal/></border>),
      ~s(</borders>),
      ~s(<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>),
      ~s(<cellXfs count="#{length(xfs)}">),
      xfs,
      ~s(</cellXfs>),
      ~s(<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>),
      ~s(</styleSheet>)
    ]
  end

  defp font(size, extra) do
    ~s(<font>#{extra}<sz val="#{size}"/><color rgb="FF1F2328"/><name val="Calibri"/><family val="2"/></font>)
  end

  defp content_types do
    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">),
      ~s(<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>),
      ~s(<Default Extension="xml" ContentType="application/xml"/>),
      ~s(<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>),
      ~s(<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>),
      ~s(<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>),
      ~s(<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>),
      ~s(</Types>)
    ]
  end

  defp root_rels do
    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">),
      ~s(<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>),
      ~s(<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>),
      ~s(</Relationships>)
    ]
  end

  defp core(item) do
    now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" ),
      ~s(xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" ),
      ~s(xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">),
      ~s(<dc:title>#{Xml.escape(Item.title(item))}</dc:title><dc:creator>OSNotepad</dc:creator>),
      ~s(<dcterms:created xsi:type="dcterms:W3CDTF">#{now}</dcterms:created>),
      ~s(</cp:coreProperties>)
    ]
  end
end
