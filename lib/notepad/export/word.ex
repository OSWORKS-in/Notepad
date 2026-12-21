defmodule Notepad.Export.Word do
  @moduledoc false
  # Word (.docx): one note as a document, written by hand as Office Open XML.
  #
  # The note's formatted text (Notepad.Notes.Content) maps to Word's own
  # styles and formatting: headings to Heading 1–3, lists to real Word
  # numbering, tables to Word tables, pictures to inline pictures, so the
  # file can be edited in Word or LibreOffice Writer like any other document.

  alias Notepad.Export.{Image, Item, Xml}

  # A4 with 2 cm margins, in twentieths of a point.
  @page_w 11_906
  @page_h 16_838
  @margin 1134
  @text_w @page_w - 2 * @margin
  # One indent step (editor indent, list level, quote): 0.75 cm.
  @step 425
  # English Metric Units: per twip, and per pixel at 96 dpi.
  @emu_twip 635
  @emu_px 9525
  @max_emu @text_w * @emu_twip
  @rule_color "D0D7DE"
  @muted "57606A"
  @code_fill "F3F5F8"
  @head_fill "EEF2F8"

  @fonts %{
    "sans" => "Noto Sans",
    "serif" => "Noto Serif",
    "mono" => "Noto Sans Mono",
    "lato" => "Lato",
    "quicksand" => "Quicksand",
    "carlito" => "Calibri",
    "caladea" => "Cambria",
    "times" => "Times New Roman"
  }
  @mono "Noto Sans Mono"
  @aligns %{"center" => "center", "right" => "right", "justify" => "both"}

  @ns ~s(xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" ) <>
        ~s(xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" ) <>
        ~s(xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" ) <>
        ~s(xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" ) <>
        ~s(xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture")

  @doc "The note as a .docx file."
  @spec render(Item.t()) :: binary()
  def render(%Item{} = item) do
    state = %{item: item, media: [], nums: [], next: 1}
    {body, state} = blocks(children(item.doc), ctx(), state)

    head = [
      para([style("Title")], runs(Item.title(item), [])),
      para([style("NoteMeta")], runs(Item.meta(item), [])),
      rule()
    ]

    document = [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<w:document #{@ns}><w:body>),
      head,
      body,
      section(),
      "</w:body></w:document>"
    ]

    media = Enum.reverse(state.media)

    Xml.package(
      [
        {"[Content_Types].xml", content_types(media)},
        {"_rels/.rels", root_rels()},
        {"docProps/core.xml", core(item)},
        {"word/document.xml", document},
        {"word/_rels/document.xml.rels", document_rels(media)},
        {"word/styles.xml", styles()},
        {"word/numbering.xml", numbering(Enum.reverse(state.nums))},
        {"word/footer1.xml", footer(item)}
      ] ++ for(m <- media, do: {"word/media/" <> m.file, m.data})
    )
  end

  # What a block is inside of: list depth, extra indent, quote, table cell.
  defp ctx, do: %{indent: 0, quote: false, list: nil, level: 0, bold: false, cell: false}

  defp children(%{"content" => list}) when is_list(list), do: list
  defp children(_), do: []

  defp blocks(nodes, ctx, state), do: Enum.map_reduce(nodes, state, &block(&1, ctx, &2))

  # ── Blocks ────────────────────────────────────────────────────────────

  defp block(%{"type" => "paragraph"} = node, ctx, state) do
    {para(ppr(node, ctx, if(ctx.quote, do: "Quote")), inline(node, ctx)), state}
  end

  defp block(%{"type" => "heading"} = node, ctx, state) do
    level = get_in(node, ["attrs", "level"]) || 1
    {para(ppr(node, ctx, "Heading#{level}"), inline(node, ctx)), state}
  end

  defp block(%{"type" => "codeBlock"} = node, ctx, state) do
    text =
      node
      |> children()
      |> Enum.map_join(fn
        %{"type" => "text", "text" => t} -> t
        %{"type" => "hardBreak"} -> "\n"
        _ -> ""
      end)

    {para(ppr(%{}, ctx, "Code"), runs(text, extra(ctx))), state}
  end

  defp block(%{"type" => "blockquote"} = node, ctx, state) do
    blocks(children(node), %{ctx | quote: true, indent: ctx.indent + 1}, state)
  end

  defp block(%{"type" => "bulletList"} = node, ctx, state) do
    {num, state} = numbering_for(:bullet, nil, state)
    list_items(node, ctx, num, state)
  end

  defp block(%{"type" => "orderedList"} = node, ctx, state) do
    start = get_in(node, ["attrs", "start"]) || 1
    {num, state} = numbering_for(:decimal, start, state)
    list_items(node, ctx, num, state)
  end

  defp block(%{"type" => "taskList"} = node, ctx, state) do
    node
    |> children()
    |> Enum.map_reduce(state, fn item, state ->
      box = if get_in(item, ["attrs", "checked"]), do: "☑ ", else: "☐ "
      item_ctx = %{ctx | list: nil, level: ctx.level + 1}
      blocks(with_box(children(item), box), item_ctx, state)
    end)
  end

  defp block(%{"type" => "table"} = node, ctx, state), do: table(node, ctx, state)

  defp block(%{"type" => "image", "attrs" => attrs}, ctx, state), do: image(attrs, ctx, state)

  defp block(%{"type" => "horizontalRule"}, _ctx, state), do: {rule(), state}

  defp block(_node, _ctx, state), do: {[], state}

  # A checklist item's box goes at the start of its first paragraph.
  defp with_box([%{"type" => type} = first | rest], box) when type in ["paragraph", "heading"] do
    box_text = %{"type" => "text", "text" => box}
    [Map.put(first, "content", [box_text | children(first)]) | rest]
  end

  defp with_box(nodes, box),
    do: [%{"type" => "paragraph", "content" => [%{"type" => "text", "text" => box}]} | nodes]

  # The first paragraph of a list item carries the number or bullet; the
  # rest of the item is indented to line up with its text.
  defp list_items(node, ctx, num, state) do
    node
    |> children()
    |> Enum.map_reduce(state, fn item, state ->
      inner = %{ctx | list: nil, level: ctx.level + 1}

      case children(item) do
        [] ->
          blocks([%{"type" => "paragraph"}], %{inner | list: {num, ctx.level}}, state)

        [first | rest] ->
          {a, state} = block(first, %{inner | list: {num, ctx.level}}, state)
          {b, state} = blocks(rest, inner, state)
          {[a | b], state}
      end
    end)
  end

  defp numbering_for(kind, start, state) do
    id = length(state.nums) + 1
    {id, %{state | nums: [{id, kind, start} | state.nums]}}
  end

  # ── Paragraph properties ──────────────────────────────────────────────

  defp ppr(node, ctx, style) do
    attrs = node["attrs"] || %{}
    own = attrs["indent"] || 0
    left = (ctx.indent + ctx.level + own) * @step

    [
      style && style(style),
      numbered(ctx),
      ctx.quote && style != "Quote" &&
        ~s(<w:pBdr><w:left w:val="single" w:sz="18" w:space="8" w:color="#{@rule_color}"/></w:pBdr>),
      spacing(ctx, style),
      left > 0 && ~s(<w:ind w:left="#{left}"#{hanging(ctx)}/>),
      Map.has_key?(@aligns, attrs["textAlign"]) &&
        ~s(<w:jc w:val="#{@aligns[attrs["textAlign"]]}"/>)
    ]
    |> Enum.filter(& &1)
  end

  # Lists and table cells sit closer together than body paragraphs.
  defp spacing(_ctx, "Code"), do: nil
  defp spacing(%{cell: true}, _style), do: ~s(<w:spacing w:after="0"/>)
  defp spacing(%{list: {_, _}}, _style), do: ~s(<w:spacing w:after="40"/>)
  defp spacing(_ctx, _style), do: nil

  defp numbered(%{list: {num, level}}),
    do: ~s(<w:numPr><w:ilvl w:val="#{min(level, 8)}"/><w:numId w:val="#{num}"/></w:numPr>)

  defp numbered(_ctx), do: nil

  defp hanging(%{list: {_, _}}), do: ~s( w:hanging="#{@step}")
  defp hanging(_ctx), do: ""

  defp style(name), do: ~s(<w:pStyle w:val="#{name}"/>)

  defp para(ppr, runs), do: ["<w:p>", pprops(ppr), runs, "</w:p>"]

  defp pprops([]), do: []
  defp pprops(ppr), do: ["<w:pPr>", ppr, "</w:pPr>"]

  defp rule do
    para(
      [
        ~s(<w:pBdr><w:bottom w:val="single" w:sz="6" w:space="1" w:color="#{@rule_color}"/></w:pBdr>)
      ],
      []
    )
  end

  # ── Text ──────────────────────────────────────────────────────────────

  defp inline(node, ctx) do
    node
    |> children()
    |> Enum.map(fn
      %{"type" => "text", "text" => text} = n -> runs(text, (n["marks"] || []) ++ extra(ctx))
      %{"type" => "hardBreak"} -> "<w:r><w:br/></w:r>"
      _ -> []
    end)
  end

  # Header cells are bold, as on screen.
  defp extra(%{bold: true}), do: [%{"type" => "bold"}]
  defp extra(_ctx), do: []

  # Text as runs: tabs and line breaks become Word's own.
  defp runs(text, marks) do
    rpr = rpr(marks)

    text
    |> Xml.clean()
    |> String.split(~r/(\r\n|\n|\r|\t)/, include_captures: true)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(fn
      "\t" -> ["<w:r>", rpr, "<w:tab/></w:r>"]
      sep when sep in ["\n", "\r\n", "\r"] -> ["<w:r>", rpr, "<w:br/></w:r>"]
      piece -> ["<w:r>", rpr, ~s(<w:t xml:space="preserve">), Xml.escape(piece), "</w:t></w:r>"]
    end)
  end

  # Run properties, in the order Word requires.
  defp rpr([]), do: []

  defp rpr(marks) do
    has = fn type -> Enum.any?(marks, &(&1["type"] == type)) end
    style = Enum.find(marks, &(&1["type"] == "textStyle"))
    highlight = Enum.find(marks, &(&1["type"] == "highlight"))

    font =
      if has.("code"), do: @mono, else: style && @fonts[get_in(style, ["attrs", "fontFamily"])]

    color = style && get_in(style, ["attrs", "color"])

    fill =
      (highlight && get_in(highlight, ["attrs", "color"])) || (has.("code") && "#" <> @code_fill)

    props =
      [
        font && ~s(<w:rFonts w:ascii="#{font}" w:hAnsi="#{font}" w:cs="#{font}"/>),
        has.("bold") && "<w:b/><w:bCs/>",
        has.("italic") && "<w:i/><w:iCs/>",
        has.("strike") && "<w:strike/>",
        color && ~s(<w:color w:val="#{hex(color)}"/>),
        has.("underline") && ~s(<w:u w:val="single"/>),
        fill && ~s(<w:shd w:val="clear" w:color="auto" w:fill="#{hex(fill)}"/>)
      ]
      |> Enum.filter(& &1)

    if props == [], do: [], else: ["<w:rPr>", props, "</w:rPr>"]
  end

  defp hex("#" <> rgb), do: String.upcase(rgb)
  defp hex(rgb), do: String.upcase(rgb)

  # ── Tables ────────────────────────────────────────────────────────────

  defp table(node, ctx, state) do
    rows = children(node)
    columns = rows |> Enum.map(&length(children(&1))) |> Enum.max(fn -> 0 end)

    if columns == 0 do
      {[], state}
    else
      width = div(@text_w - (ctx.indent + ctx.level) * @step, columns)
      cell_ctx = %{ctx | indent: 0, level: 0, list: nil, quote: false, cell: true}

      {rows_xml, state} =
        Enum.map_reduce(rows, state, fn row, state ->
          cells = children(row)
          header? = cells != [] and Enum.all?(cells, &(&1["type"] == "tableHeader"))

          {cells_xml, state} =
            cells
            |> pad(columns)
            |> Enum.map_reduce(state, fn cell, state ->
              head? = cell["type"] == "tableHeader"
              {content, state} = blocks(children(cell), %{cell_ctx | bold: head?}, state)
              content = if content == [] or content == [[]], do: "<w:p/>", else: content

              {[
                 "<w:tc><w:tcPr>",
                 ~s(<w:tcW w:w="#{width}" w:type="dxa"/>),
                 head? && ~s(<w:shd w:val="clear" w:color="auto" w:fill="#{@head_fill}"/>),
                 "</w:tcPr>",
                 content,
                 "</w:tc>"
               ]
               |> Enum.filter(& &1), state}
            end)

          {["<w:tr>", header? && "<w:trPr><w:tblHeader/></w:trPr>", cells_xml, "</w:tr>"]
           |> Enum.filter(& &1), state}
        end)

      indent = (ctx.indent + ctx.level) * @step

      xml = [
        "<w:tbl><w:tblPr>",
        ~s(<w:tblW w:w="#{width * columns}" w:type="dxa"/>),
        indent > 0 && ~s(<w:tblInd w:w="#{indent}" w:type="dxa"/>),
        "<w:tblBorders>",
        for(
          side <- ~w(top left bottom right insideH insideV),
          do: ~s(<w:#{side} w:val="single" w:sz="4" w:space="0" w:color="#{@rule_color}"/>)
        ),
        "</w:tblBorders>",
        ~s(<w:tblLayout w:type="fixed"/>),
        ~s(<w:tblCellMar><w:top w:w="60" w:type="dxa"/><w:left w:w="100" w:type="dxa"/>),
        ~s(<w:bottom w:w="60" w:type="dxa"/><w:right w:w="100" w:type="dxa"/></w:tblCellMar>),
        "</w:tblPr><w:tblGrid>",
        List.duplicate(~s(<w:gridCol w:w="#{width}"/>), columns),
        "</w:tblGrid>",
        rows_xml,
        "</w:tbl>",
        # Word needs a paragraph between a table and what follows it.
        ~s(<w:p><w:pPr><w:spacing w:after="0"/></w:pPr></w:p>)
      ]

      {Enum.filter(xml, & &1), state}
    end
  end

  defp pad(cells, columns) do
    cells ++ List.duplicate(%{"type" => "tableCell"}, max(columns - length(cells), 0))
  end

  # ── Pictures ──────────────────────────────────────────────────────────

  defp image(attrs, ctx, state) do
    with %{} = asset <- Item.asset(state.item, attrs),
         {:ok, {w, h}} <- Image.size(asset.data),
         {:ok, ext} <- extension(asset.data) do
      n = state.next
      rid = "rIdImg#{n}"
      file = "image#{n}.#{ext}"
      max = @max_emu - (ctx.indent + ctx.level) * @step * @emu_twip
      cx = min(w * @emu_px, max)
      cy = round(h * cx / w)
      alt = Xml.escape(attrs["alt"] || "")

      drawing = [
        "<w:r><w:drawing>",
        ~s(<wp:inline distT="0" distB="0" distL="0" distR="0">),
        ~s(<wp:extent cx="#{cx}" cy="#{cy}"/>),
        ~s(<wp:docPr id="#{n}" name="Picture #{n}" descr="#{alt}"/>),
        ~s(<wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr>),
        ~s(<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">),
        ~s(<pic:pic><pic:nvPicPr><pic:cNvPr id="#{n}" name="#{file}"/><pic:cNvPicPr/></pic:nvPicPr>),
        ~s(<pic:blipFill><a:blip r:embed="#{rid}"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>),
        ~s(<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="#{cx}" cy="#{cy}"/></a:xfrm>),
        ~s(<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic>),
        ~s(</a:graphicData></a:graphic></wp:inline></w:drawing></w:r>)
      ]

      media = %{rid: rid, file: file, ext: ext, data: asset.data}
      state = %{state | media: [media | state.media], next: n + 1}
      {para(ppr(%{}, ctx, nil), drawing), state}
    else
      _ -> {[], state}
    end
  end

  defp extension(data) do
    case Notepad.Notes.image_type(data) do
      {:ok, "image/png"} -> {:ok, "png"}
      {:ok, "image/jpeg"} -> {:ok, "jpeg"}
      {:ok, "image/gif"} -> {:ok, "gif"}
      {:ok, "image/webp"} -> {:ok, "webp"}
      _ -> :error
    end
  end

  # ── The package's parts ───────────────────────────────────────────────

  defp section do
    [
      "<w:sectPr>",
      ~s(<w:footerReference w:type="default" r:id="rIdFooter"/>),
      ~s(<w:pgSz w:w="#{@page_w}" w:h="#{@page_h}"/>),
      ~s(<w:pgMar w:top="#{@margin}" w:right="#{@margin}" w:bottom="#{@margin}" w:left="#{@margin}" ),
      ~s(w:header="567" w:footer="567" w:gutter="0"/>),
      "</w:sectPr>"
    ]
  end

  defp footer(item) do
    field = fn code ->
      [
        ~s(<w:r><w:fldChar w:fldCharType="begin"/></w:r>),
        ~s(<w:r><w:instrText xml:space="preserve"> #{code} </w:instrText></w:r>),
        ~s(<w:r><w:fldChar w:fldCharType="separate"/></w:r>),
        ~s(<w:r><w:t>1</w:t></w:r>),
        ~s(<w:r><w:fldChar w:fldCharType="end"/></w:r>)
      ]
    end

    title = item |> Item.title() |> String.slice(0, 60)

    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<w:ftr #{@ns}>),
      ~s(<w:p><w:pPr><w:pStyle w:val="Footer"/></w:pPr>),
      runs("Notepad · " <> title, []),
      ~s(<w:r><w:tab/></w:r>),
      runs("Page ", []),
      field.("PAGE"),
      runs(" of ", []),
      field.("NUMPAGES"),
      "</w:p></w:ftr>"
    ]
  end

  defp styles do
    heading = fn level, size, before ->
      ~s(<w:style w:type="paragraph" w:styleId="Heading#{level}"><w:name w:val="heading #{level}"/>) <>
        ~s(<w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:uiPriority w:val="9"/><w:qFormat/>) <>
        ~s(<w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="#{before}" w:after="80"/>) <>
        ~s(<w:outlineLvl w:val="#{level - 1}"/></w:pPr>) <>
        ~s(<w:rPr><w:b/><w:bCs/><w:sz w:val="#{size}"/><w:szCs w:val="#{size}"/></w:rPr></w:style>)
    end

    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">),
      ~s(<w:docDefaults><w:rPrDefault><w:rPr>),
      ~s(<w:rFonts w:ascii="Noto Sans" w:hAnsi="Noto Sans" w:eastAsia="Noto Sans" w:cs="Nirmala UI"/>),
      ~s(<w:color w:val="1F2328"/><w:sz w:val="21"/><w:szCs w:val="21"/><w:lang w:val="en-IN"/>),
      ~s(</w:rPr></w:rPrDefault>),
      ~s(<w:pPrDefault><w:pPr><w:spacing w:after="120" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault>),
      ~s(</w:docDefaults>),
      ~s(<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>),
      ~s(<w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:basedOn w:val="Normal"/>),
      ~s(<w:next w:val="Normal"/><w:qFormat/><w:pPr><w:spacing w:after="60"/></w:pPr>),
      ~s(<w:rPr><w:b/><w:bCs/><w:sz w:val="40"/><w:szCs w:val="40"/></w:rPr></w:style>),
      ~s(<w:style w:type="paragraph" w:customStyle="1" w:styleId="NoteMeta"><w:name w:val="Note details"/>),
      ~s(<w:basedOn w:val="Normal"/><w:pPr><w:spacing w:after="60"/></w:pPr>),
      ~s(<w:rPr><w:color w:val="#{@muted}"/><w:sz w:val="18"/><w:szCs w:val="18"/></w:rPr></w:style>),
      heading.(1, 32, 280),
      heading.(2, 27, 240),
      heading.(3, 23, 200),
      ~s(<w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:qFormat/>),
      ~s(<w:pPr><w:pBdr><w:left w:val="single" w:sz="18" w:space="8" w:color="#{@rule_color}"/></w:pBdr></w:pPr>),
      ~s(<w:rPr><w:i/><w:iCs/><w:color w:val="#{@muted}"/></w:rPr></w:style>),
      ~s(<w:style w:type="paragraph" w:customStyle="1" w:styleId="Code"><w:name w:val="Code"/><w:basedOn w:val="Normal"/>),
      ~s(<w:pPr><w:shd w:val="clear" w:color="auto" w:fill="#{@code_fill}"/><w:spacing w:after="120" w:line="240" w:lineRule="auto"/></w:pPr>),
      ~s(<w:rPr><w:rFonts w:ascii="#{@mono}" w:hAnsi="#{@mono}" w:cs="#{@mono}"/><w:sz w:val="18"/><w:szCs w:val="18"/></w:rPr></w:style>),
      ~s(<w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/><w:basedOn w:val="Normal"/></w:style>),
      ~s(<w:style w:type="paragraph" w:styleId="Footer"><w:name w:val="footer"/><w:basedOn w:val="Normal"/>),
      ~s(<w:pPr><w:tabs><w:tab w:val="right" w:pos="#{@text_w}"/></w:tabs><w:spacing w:after="0"/></w:pPr>),
      ~s(<w:rPr><w:color w:val="#{@muted}"/><w:sz w:val="16"/><w:szCs w:val="16"/></w:rPr></w:style>),
      ~s(</w:styles>)
    ]
  end

  # Bullets cycle • ◦ ▪ and numbers 1. a. i. by level. Each numbered list has
  # its own numbering, so it counts from its own start.
  defp numbering(nums) do
    level = fn kind, i ->
      {fmt, text} =
        case kind do
          :bullet -> {"bullet", Enum.at(["•", "◦", "▪"], rem(i, 3))}
          :decimal -> {Enum.at(["decimal", "lowerLetter", "lowerRoman"], rem(i, 3)), "%#{i + 1}."}
        end

      ~s(<w:lvl w:ilvl="#{i}"><w:start w:val="1"/><w:numFmt w:val="#{fmt}"/>) <>
        ~s(<w:lvlText w:val="#{text}"/><w:lvlJc w:val="left"/>) <>
        ~s(<w:pPr><w:ind w:left="#{(i + 1) * @step}" w:hanging="#{@step}"/></w:pPr></w:lvl>)
    end

    abstract = fn id, kind ->
      [
        ~s(<w:abstractNum w:abstractNumId="#{id}"><w:multiLevelType w:val="hybridMultilevel"/>),
        for(i <- 0..8, do: level.(kind, i)),
        "</w:abstractNum>"
      ]
    end

    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">),
      abstract.(0, :bullet),
      abstract.(1, :decimal),
      for {id, kind, start} <- nums do
        abstract_id = if kind == :bullet, do: 0, else: 1

        override =
          if kind == :decimal do
            for i <- 0..8 do
              ~s(<w:lvlOverride w:ilvl="#{i}"><w:startOverride w:val="#{if i == 0, do: start || 1, else: 1}"/></w:lvlOverride>)
            end
          else
            []
          end

        [
          ~s(<w:num w:numId="#{id}"><w:abstractNumId w:val="#{abstract_id}"/>),
          override,
          "</w:num>"
        ]
      end,
      "</w:numbering>"
    ]
  end

  defp content_types(media) do
    types = %{
      "png" => "image/png",
      "jpeg" => "image/jpeg",
      "gif" => "image/gif",
      "webp" => "image/webp"
    }

    exts = media |> Enum.map(& &1.ext) |> Enum.uniq()

    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">),
      ~s(<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>),
      ~s(<Default Extension="xml" ContentType="application/xml"/>),
      for(ext <- exts, do: ~s(<Default Extension="#{ext}" ContentType="#{types[ext]}"/>)),
      ~s(<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>),
      ~s(<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>),
      ~s(<Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>),
      ~s(<Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>),
      ~s(<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>),
      ~s(</Types>)
    ]
  end

  defp root_rels do
    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">),
      ~s(<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>),
      ~s(<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>),
      ~s(</Relationships>)
    ]
  end

  defp document_rels(media) do
    rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"

    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">),
      ~s(<Relationship Id="rIdStyles" Type="#{rel}styles" Target="styles.xml"/>),
      ~s(<Relationship Id="rIdNumbering" Type="#{rel}numbering" Target="numbering.xml"/>),
      ~s(<Relationship Id="rIdFooter" Type="#{rel}footer" Target="footer1.xml"/>),
      for(
        m <- media,
        do: ~s(<Relationship Id="#{m.rid}" Type="#{rel}image" Target="media/#{m.file}"/>)
      ),
      ~s(</Relationships>)
    ]
  end

  defp core(item) do
    stamp = fn
      nil -> ""
      dt -> dt |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    end

    [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" ),
      ~s(xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" ),
      ~s(xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">),
      ~s(<dc:title>#{Xml.escape(Item.title(item))}</dc:title>),
      ~s(<dc:creator>#{Xml.escape(item.owner)}</dc:creator>),
      ~s(<dcterms:created xsi:type="dcterms:W3CDTF">#{stamp.(item.created)}</dcterms:created>),
      ~s(<dcterms:modified xsi:type="dcterms:W3CDTF">#{stamp.(item.updated)}</dcterms:modified>),
      ~s(</cp:coreProperties>)
    ]
  end
end
