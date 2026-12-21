defmodule Notepad.Export.Excel do
  @moduledoc false
  # Excel (.xlsx): one sheet, "Notes", one row per note. Written by hand as
  # Office Open XML, so no extra library is needed:
  #
  #   * a bold, shaded header row, frozen, with filter buttons;
  #   * the amount as a number in rupees, the dates as real dates (local time),
  #     so they sort and add up;
  #   * text as inline strings, which Excel never runs as a formula;
  #   * the body wrapped, top-aligned, cut at Excel's 32,767 characters a cell.

  alias Notepad.LocalTime
  alias Notepad.Export.{Item, Xml}

  @columns [
    {"Note ID", 8},
    {"Title", 32},
    {"Owner", 16},
    {"Amount (₹)", 16},
    {"Created", 19},
    {"Updated", 19},
    {"Body", 80}
  ]
  @letters ~w(A B C D E F G)
  @cell_max 32_767
  @continued "… (continued in Notepad)"
  # How many lines of a long note a row shows before it is cut off on screen
  # (the cell still holds it all).
  @max_lines 27
  @line_height 15

  # Cell styles, by their index in styles.xml.
  @s_header 1
  @s_top 2
  @s_amount 3
  @s_date 4
  @s_wrap 5
  @s_header_right 6

  @doc "Writes `items` to `path` and returns how many there were."
  @spec write(String.t(), Enumerable.t()) :: non_neg_integer()
  def write(path, items) do
    {rows, count} =
      Enum.map_reduce(items, 0, fn item, n -> {row(item, n + 2), n + 1} end)

    last = "G#{count + 1}"

    File.write!(
      path,
      Xml.package([
        {"[Content_Types].xml", content_types()},
        {"_rels/.rels", root_rels()},
        {"docProps/core.xml", core()},
        {"xl/workbook.xml", workbook(count + 1)},
        {"xl/_rels/workbook.xml.rels", workbook_rels()},
        {"xl/styles.xml", styles()},
        {"xl/worksheets/sheet1.xml", sheet(rows, last)}
      ])
    )

    count
  end

  defp row(%Item{} = item, r) do
    body = fit(Xml.clean(item.body || ""))
    title = Xml.clean(item.title || "")

    lines =
      max(lines(body, 88), lines(title, 34))
      |> min(@max_lines)
      |> max(1)

    height = if lines > 1, do: ~s( ht="#{lines * @line_height}" customHeight="1"), else: ""

    [
      ~s(<row r="#{r}"#{height}>),
      number("A", r, item.id, @s_top),
      text("B", r, title, @s_wrap),
      text("C", r, item.owner, @s_top),
      amount(r, item.amount_paise),
      date("E", r, item.created),
      date("F", r, item.updated),
      text("G", r, body, @s_wrap),
      "</row>"
    ]
  end

  defp number(col, r, n, s), do: ~s(<c r="#{col}#{r}" s="#{s}"><v>#{n}</v></c>)

  defp amount(r, nil), do: ~s(<c r="D#{r}" s="#{@s_amount}"/>)

  defp amount(r, paise) do
    rupees = :erlang.float_to_binary(paise / 100, decimals: 2)
    ~s(<c r="D#{r}" s="#{@s_amount}"><v>#{rupees}</v></c>)
  end

  defp date(col, r, nil), do: ~s(<c r="#{col}#{r}" s="#{@s_date}"/>)

  defp date(col, r, utc) do
    local = LocalTime.to_local(utc)
    {seconds, _} = NaiveDateTime.to_time(local) |> Time.to_seconds_after_midnight()
    days = Date.diff(NaiveDateTime.to_date(local), ~D[1899-12-30])
    serial = :erlang.float_to_binary(days + seconds / 86_400, decimals: 6)
    ~s(<c r="#{col}#{r}" s="#{@s_date}"><v>#{serial}</v></c>)
  end

  defp text(col, r, value, s) do
    ~s(<c r="#{col}#{r}" s="#{s}" t="inlineStr"><is><t xml:space="preserve">#{Xml.escape(value)}</t></is></c>)
  end

  # Lines a cell needs at about `width` characters a line.
  defp lines("", _width), do: 1

  defp lines(text, width) do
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

  # ── The package's parts ───────────────────────────────────────────────

  defp sheet(rows, last) do
    header =
      for {{name, _width}, col} <- Enum.zip(@columns, @letters) do
        text(col, 1, name, if(col == "D", do: @s_header_right, else: @s_header))
      end

    cols =
      for {{_name, width}, i} <- Enum.with_index(@columns, 1) do
        ~s(<col min="#{i}" max="#{i}" width="#{width}" customWidth="1"/>)
      end

    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" ),
      ~s(xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">),
      ~s(<sheetPr><pageSetUpPr fitToPage="1"/></sheetPr>),
      ~s(<dimension ref="A1:#{last}"/>),
      ~s(<sheetViews><sheetView workbookViewId="0">),
      ~s(<pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>),
      ~s(<selection pane="bottomLeft" activeCell="A2" sqref="A2"/>),
      ~s(</sheetView></sheetViews>),
      ~s(<sheetFormatPr defaultRowHeight="#{@line_height}"/>),
      "<cols>",
      cols,
      "</cols><sheetData>",
      ~s(<row r="1" ht="20" customHeight="1">),
      header,
      "</row>",
      rows,
      "</sheetData>",
      ~s(<autoFilter ref="A1:#{last}"/>),
      ~s(<pageMargins left="0.5" right="0.5" top="0.6" bottom="0.6" header="0.3" footer="0.3"/>),
      ~s(<pageSetup paperSize="9" orientation="landscape" fitToWidth="1" fitToHeight="0"/>),
      ~s(<headerFooter><oddFooter>&amp;L&amp;8Notepad&amp;R&amp;8Page &amp;P of &amp;N</oddFooter></headerFooter>),
      "</worksheet>"
    ]
  end

  defp workbook(last_row) do
    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" ),
      ~s(xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">),
      ~s(<bookViews><workbookView/></bookViews>),
      ~s(<sheets><sheet name="Notes" sheetId="1" r:id="rId1"/></sheets>),
      ~s(<definedNames>),
      ~s(<definedName name="_xlnm._FilterDatabase" localSheetId="0" hidden="1">Notes!$A$1:$G$#{last_row}</definedName>),
      ~s(<definedName name="_xlnm.Print_Titles" localSheetId="0">Notes!$1:$1</definedName>),
      ~s(</definedNames>),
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

  # Number formats: 164 rupees, 165 date and time. Styles (cellXfs): 0 plain,
  # 1 header, 2 top-aligned, 3 amount, 4 date, 5 wrapped text, 6 header over
  # the amounts (right-aligned like them).
  defp styles do
    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">),
      ~s(<numFmts count="2">),
      # Indian grouping, as Notepad shows it: ₹12,34,567.50.
      ~s(<numFmt numFmtId="164" formatCode="[&gt;=10000000]&quot;₹&quot;##\\,##\\,##\\,##0.00;[&gt;=100000]&quot;₹&quot;##\\,##\\,##0.00;&quot;₹&quot;#,##0.00"/>),
      ~s(<numFmt numFmtId="165" formatCode="dd\\ mmm\\ yyyy&quot;, &quot;hh:mm"/>),
      ~s(</numFmts>),
      ~s(<fonts count="2">),
      ~s(<font><sz val="11"/><color rgb="FF1F2328"/><name val="Calibri"/><family val="2"/></font>),
      ~s(<font><b/><sz val="11"/><color rgb="FF1F2328"/><name val="Calibri"/><family val="2"/></font>),
      ~s(</fonts>),
      ~s(<fills count="3">),
      ~s(<fill><patternFill patternType="none"/></fill>),
      ~s(<fill><patternFill patternType="gray125"/></fill>),
      ~s(<fill><patternFill patternType="solid"><fgColor rgb="FFEEF2F8"/><bgColor indexed="64"/></patternFill></fill>),
      ~s(</fills>),
      ~s(<borders count="2">),
      ~s(<border><left/><right/><top/><bottom/><diagonal/></border>),
      ~s(<border><left/><right/><top/><bottom style="thin"><color rgb="FFB6C0CE"/></bottom><diagonal/></border>),
      ~s(</borders>),
      ~s(<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>),
      ~s(<cellXfs count="7">),
      ~s(<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>),
      ~s(<xf numFmtId="0" fontId="1" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment vertical="center"/></xf>),
      ~s(<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment horizontal="left" vertical="top"/></xf>),
      ~s(<xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyAlignment="1"><alignment horizontal="right" vertical="top" indent="1"/></xf>),
      ~s(<xf numFmtId="165" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyAlignment="1"><alignment horizontal="left" vertical="top"/></xf>),
      ~s(<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>),
      ~s(<xf numFmtId="0" fontId="1" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center" indent="1"/></xf>),
      ~s(</cellXfs>),
      ~s(<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>),
      ~s(</styleSheet>)
    ]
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

  defp core do
    now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" ),
      ~s(xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" ),
      ~s(xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">),
      ~s(<dc:title>Notes</dc:title><dc:creator>Notepad</dc:creator>),
      ~s(<dcterms:created xsi:type="dcterms:W3CDTF">#{now}</dcterms:created>),
      ~s(</cp:coreProperties>)
    ]
  end
end
