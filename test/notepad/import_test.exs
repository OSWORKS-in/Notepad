defmodule Notepad.ImportTest do
  use Notepad.DataCase, async: false
  @moduletag :capture_log

  import Ecto.Query
  alias Notepad.{Export, Import, Notes, Repo}
  alias Notepad.Audit.Entry

  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAADUlEQVR4nGP4zwAE/wEHAAH/4iOeWQAAAABJRU5ErkJggg=="
       )

  setup do
    user = user_fixture(username: "uma")
    %{user: user, dir: tmp_folder("import")}
  end

  defp text(t), do: %{"type" => "text", "text" => t}
  defp para(t), do: %{"type" => "paragraph", "content" => [text(t)]}

  defp rich_note(user) do
    note = note_fixture(user, title: "Rent receipt", amount: "1500")
    {:ok, asset} = Notes.add_asset(user, note.id, %{filename: "dot.png", data: @png})

    content = %{
      "type" => "doc",
      "content" => [
        %{"type" => "heading", "attrs" => %{"level" => 2}, "content" => [text("December")]},
        %{
          "type" => "paragraph",
          "attrs" => %{"textAlign" => "center"},
          "content" => [
            %{"type" => "text", "text" => "Paid", "marks" => [%{"type" => "bold"}]},
            text(" வணக்கம் ₹ & <tag>")
          ]
        },
        %{
          "type" => "bulletList",
          "content" => [%{"type" => "listItem", "content" => [para("one")]}]
        },
        %{
          "type" => "taskList",
          "content" => [
            %{"type" => "taskItem", "attrs" => %{"checked" => true}, "content" => [para("done")]}
          ]
        },
        %{
          "type" => "table",
          "content" => [
            %{
              "type" => "tableRow",
              "content" => [
                %{"type" => "tableHeader", "content" => [para("Item")]},
                %{"type" => "tableHeader", "content" => [para("Cost")]}
              ]
            },
            %{
              "type" => "tableRow",
              "content" => [
                %{"type" => "tableCell", "content" => [para("Rent")]},
                %{"type" => "tableCell", "content" => [para("1500")]}
              ]
            }
          ]
        },
        %{"type" => "image", "attrs" => %{"src" => "/notes/#{note.id}/assets/#{asset.id}"}}
      ]
    }

    {:ok, note} = Notes.update_note(user, note.id, %{"content" => content})
    note
  end

  defp export_file(user, note, format, dir) do
    {:ok, %{path: path}} =
      Export.export(user, %{format: format, scope: {:note, note.id}, folder: dir})

    path
  end

  defp import_path(user, path, name \\ nil),
    do: Import.import_file(user, %{path: path, name: name || Path.basename(path)})

  defp write(dir, name, data) do
    path = Path.join(dir, name)
    File.write!(path, data)
    path
  end

  # The content with picture addresses taken out, which differ by note.
  defp shape(%{"type" => "image", "attrs" => attrs} = node),
    do: %{node | "attrs" => Map.put(attrs, "src", "picture")}

  defp shape(%{"content" => list} = node) when is_list(list),
    do: %{node | "content" => Enum.map(list, &shape/1)}

  defp shape(node), do: node

  defp srcs(%{"type" => "image", "attrs" => %{"src" => src}}), do: [src]
  defp srcs(%{"content" => list}) when is_list(list), do: Enum.flat_map(list, &srcs/1)
  defp srcs(_), do: []

  defp types(%{"content" => list}), do: Enum.map(list, & &1["type"])

  defp zip(parts) do
    files = for {name, data} <- parts, do: {String.to_charlist(name), data}
    {:ok, {_, bin}} = :zip.create(~c"file.zip", files, [:memory])
    bin
  end

  defp last_import do
    Repo.one!(from e in Entry, where: e.action == "note_import", order_by: [desc: e.id], limit: 1)
  end

  describe "a file OSNotepad exported comes back as it was" do
    for format <- [:docx, :xlsx] do
      test "#{format}", %{user: user, dir: dir} do
        note = rich_note(user)
        path = export_file(user, note, unquote(format), dir)

        assert {:ok, copy, false} = import_path(user, path)
        assert copy.id != note.id
        assert copy.title == "Rent receipt"
        assert copy.amount_paise == 150_000
        assert shape(copy.content) == shape(note.content)

        assert [src] = srcs(copy.content)
        assert src =~ ~r"^/notes/#{copy.id}/assets/\d+$"

        assert {:ok, [%{content_type: "image/png", byte_size: 70}]} =
                 Notes.list_assets(user, copy.id)

        assert %{note_id: id, details: details} = last_import()
        assert id == copy.id
        assert details["format"] == to_string(unquote(format))
        assert details["file"] == Path.basename(path)
        assert details["new"]["title"] == "Rent receipt"
      end
    end

    @tag :pdf_tool
    test "pdf", %{user: user, dir: dir} do
      note = rich_note(user)
      path = export_file(user, note, :pdf, dir)

      assert {:ok, copy, false} = import_path(user, path)
      assert copy.title == "Rent receipt"
      assert copy.amount_paise == 150_000
      assert shape(copy.content) == shape(note.content)
      assert {:ok, [_]} = Notes.list_assets(user, copy.id)
    end

    test "csv: title, amount and content, without formatting", %{user: user, dir: dir} do
      note = rich_note(user)
      {:ok, note} = Notes.update_note(user, note.id, %{"title" => "=SUM(A1)"})
      path = export_file(user, note, :csv, dir)

      assert {:ok, copy, false} = import_path(user, path)
      assert copy.title == "=SUM(A1)"
      assert copy.amount_paise == 150_000
      assert copy.body =~ "Paid வணக்கம் ₹ & <tag>"
      assert "bulletList" in types(copy.content)
      assert "table" in types(copy.content)
    end

    test "a Word file edited after export is read as edited", %{user: user, dir: dir} do
      note = rich_note(user)
      path = export_file(user, note, :docx, dir)
      {:ok, entries} = :zip.unzip(String.to_charlist(path), [:memory])

      parts =
        for {name, data} <- entries do
          name = List.to_string(name)

          if name == "word/document.xml",
            do: {name, String.replace(data, "December", "January")},
            else: {name, data}
        end

      edited = write(dir, "edited.docx", zip(parts))
      assert {:ok, copy, _} = import_path(user, edited)
      assert copy.body =~ "January"
      refute copy.body =~ "December"
    end
  end

  describe "files from other programs" do
    test "Word: headings, marks, alignment, lists and a table", %{user: user, dir: dir} do
      w = ~s(xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main")

      document = """
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <w:document #{w}><w:body>
      <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Trip plan</w:t></w:r></w:p>
      <w:p><w:pPr><w:jc w:val="right"/></w:pPr>
        <w:r><w:rPr><w:b/></w:rPr><w:t>Bold</w:t></w:r><w:r><w:t xml:space="preserve"> and plain</w:t></w:r></w:p>
      <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Tickets</w:t></w:r></w:p>
      <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Hotel</w:t></w:r></w:p>
      <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Day</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Place</w:t></w:r></w:p></w:tc></w:tr>
      <w:tr><w:tc><w:p><w:r><w:t>1</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Madurai</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
      </w:body></w:document>
      """

      numbering = """
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <w:numbering #{w}>
      <w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/></w:lvl></w:abstractNum>
      <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
      </w:numbering>
      """

      path =
        write(
          dir,
          "plan.docx",
          zip([{"word/document.xml", document}, {"word/numbering.xml", numbering}])
        )

      assert {:ok, note, false} = import_path(user, path)
      assert note.title == "Trip plan"

      assert [aligned, list, table | _] = note.content["content"]
      assert aligned["attrs"]["textAlign"] == "right"

      assert [%{"text" => "Bold", "marks" => [%{"type" => "bold"}]}, %{"text" => " and plain"}] =
               aligned["content"]

      assert %{"type" => "bulletList", "content" => [_, _]} = list
      assert %{"type" => "table", "content" => [_, _]} = table
      assert note.body =~ "Madurai"
      assert %{details: %{"format" => "docx"}} = last_import()
    end

    test "Word: spaces, numbering, gaps, indents and tabs come in tidy", %{user: user, dir: dir} do
      w = ~s(xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main")
      p = fn inner -> "<w:p>#{inner}</w:p>" end
      run = fn text -> ~s(<w:r><w:t xml:space="preserve">#{text}</w:t></w:r>) end

      num = fn id, level, text ->
        p.(
          ~s(<w:pPr><w:numPr><w:ilvl w:val="#{level}"/><w:numId w:val="#{id}"/></w:numPr></w:pPr>) <>
            run.(text)
        )
      end

      document = """
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <w:document #{w}><w:body>
      <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr>#{run.("Report")}</w:p>
      #{p.("")}
      #{p.(run.("Details") <> run.(" ") <> run.("of") <> run.(" ") <> run.("the Host"))}
      #{num.("2", 0, "First")}
      #{p.(run.("Between"))}
      #{num.("2", 0, "Second")}
      #{p.("")}#{p.("")}#{p.("")}
      #{p.(run.("After gaps"))}
      #{num.("3", 0, "Top")}
      #{num.("3", 1, "Sub")}
      #{p.(~s(<w:pPr><w:ind w:left="1440" w:hanging="360"/></w:pPr>) <> run.("Indented"))}
      #{p.("<w:r><w:tab/><w:tab/></w:r>" <> run.("Tabbed"))}
      #{p.(run.("Name:") <> "<w:r><w:tab/><w:tab/><w:tab/></w:r>" <> run.("Value"))}
      #{p.("")}#{p.("")}
      </w:body></w:document>
      """

      level = fn ilvl, text ->
        ~s(<w:lvl w:ilvl="#{ilvl}"><w:start w:val="1"/><w:numFmt w:val="decimal"/>) <>
          ~s(<w:lvlText w:val="#{text}"/></w:lvl>)
      end

      numbering = """
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <w:numbering #{w}>
      <w:abstractNum w:abstractNumId="1">#{level.(0, "%1.")}</w:abstractNum>
      <w:abstractNum w:abstractNumId="2">#{level.(0, "%1.")}#{level.(1, "%1.%2.")}</w:abstractNum>
      <w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>
      <w:num w:numId="3"><w:abstractNumId w:val="2"/></w:num>
      </w:numbering>
      """

      path =
        write(
          dir,
          "report.docx",
          zip([{"word/document.xml", document}, {"word/numbering.xml", numbering}])
        )

      assert {:ok, note, false} = import_path(user, path)
      assert note.title == "Report"

      plain = fn node -> node |> Map.get("content", []) |> Enum.map_join(&(&1["text"] || "")) end

      summary =
        Enum.map(note.content["content"], fn
          %{"type" => "orderedList", "content" => items} = list ->
            start = get_in(list, ["attrs", "start"]) || 1
            {:ol, start, Enum.map(items, &plain.(hd(&1["content"])))}

          %{"type" => "paragraph"} = para ->
            {:p, plain.(para), get_in(para, ["attrs", "indent"])}
        end)

      assert summary == [
               {:p, "Details of the Host", nil},
               {:ol, 1, ["First"]},
               {:p, "Between", nil},
               {:ol, 2, ["Second"]},
               {:p, "", nil},
               {:p, "After gaps", nil},
               {:ol, 1, ["Top"]},
               {:p, "1.1. Sub", 1},
               {:p, "Indented", 2},
               {:p, "Tabbed", 2},
               {:p, "Name:\tValue", nil}
             ]
    end

    test "Excel: each sheet as a table", %{user: user, dir: dir} do
      workbook = """
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
      <sheets><sheet name="Costs" sheetId="1" r:id="rId1"/></sheets></workbook>
      """

      rels = """
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
      <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
      </Relationships>
      """

      strings = """
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
      <si><t>Item</t></si><si><t>Cost</t></si><si><t>Milk</t></si></sst>
      """

      sheet = """
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
      <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>
      <row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2"><v>42.5</v></c></row>
      </sheetData></worksheet>
      """

      path =
        write(
          dir,
          "costs.xlsx",
          zip([
            {"xl/workbook.xml", workbook},
            {"xl/_rels/workbook.xml.rels", rels},
            {"xl/sharedStrings.xml", strings},
            {"xl/worksheets/sheet1.xml", sheet}
          ])
        )

      assert {:ok, note, false} = import_path(user, path)
      assert note.title == "costs"
      assert [%{"type" => "table", "content" => [header, row]}] = note.content["content"]
      assert [%{"type" => "tableHeader"}, _] = header["content"]
      assert note.body =~ "Milk"
      assert note.body =~ "42.5"
      assert row["type"] == "tableRow"
    end

    test "CSV: any separator, as a table, formulas kept as text", %{user: user, dir: dir} do
      path = write(dir, "people.csv", "\uFEFFName;Age;Sum\r\nAsha;30;=1+1\r\nRavi;41;\r\n")

      assert {:ok, note, false} = import_path(user, path)
      assert note.title == "people"
      assert [%{"type" => "table", "content" => [header, _, _]}] = note.content["content"]
      assert [%{"type" => "tableHeader"} | _] = header["content"]
      assert note.body =~ "=1+1"
    end

    test "CSV: OSNotepad's older one-row layout", %{user: user, dir: dir} do
      csv =
        "Note ID,Title,Owner,Amount (Rs),Created,Updated,Body\r\n" <>
          "4,Groceries,uma,250.00,1 Dec 2026,2 Dec 2026,\"Milk\nBread\"\r\n"

      path = write(dir, "old.csv", csv)
      assert {:ok, note, false} = import_path(user, path)
      assert note.title == "Groceries"
      assert note.amount_paise == 25_000
      assert note.body =~ "Milk"
      assert note.body =~ "Bread"
    end

    test "PDF lines are put back together as headings, paragraphs and lists" do
      header = fn n -> {"Project Guide — Page #{n}", 72, 40, 9, 200} end

      pages = [
        pdf_page([
          header.(1),
          {"Project Guide", 72, 100, 24, 230},
          {"Overview", 72, 140, 16, 140},
          {"This is a long paragraph that wraps across the line and", 72, 170, 11, 540},
          {"carries on to the next line where it ends.", 72, 184, 11, 300},
          {"Name: Ravi", 72, 212, 11, 150},
          {"Phone: 123", 72, 226, 11, 150},
          {"1. Executive overview", 72, 254, 11, 200},
          {"The work starts in January and goes on for the whole year, as", 72, 282, 11, 540},
          {"agreed with the team.", 72, 296, 11, 200},
          {"• Pay rent", 72, 324, 11, 130},
          {"• Buy milk", 72, 338, 11, 130},
          {"◦ Full cream", 90, 352, 11, 170},
          {"A line in the middle.", 256, 380, 11, 356},
          {"This paragraph goes over the page break and does not stop at the", 72, 420, 11, 540},
          {"3", 300, 760, 9, 306}
        ]),
        pdf_page([
          header.(2),
          {"bottom of the page.", 72, 80, 11, 180},
          {"There is a word broken at the end of this line, hyphen-", 72, 108, 11, 540},
          {"ated here.", 72, 122, 11, 130},
          {"22 December 2026", 450, 150, 11, 540},
          {"An indented note sits here.", 144, 178, 11, 300},
          {"Page 4 of 9", 280, 760, 9, 330}
        ])
      ]

      assert {:ok, %{title: "Project Guide", blocks: blocks}} =
               Notepad.Import.Pdf.from_result(%{"pages" => pages}, "guide.pdf")

      assert [
               {:h, 2, "Overview"},
               {:p, nil,
                "This is a long paragraph that wraps across the line and carries on" <> _},
               {:p, nil, "Name: Ravi\nPhone: 123"},
               {:h, 3, "1. Executive overview"},
               {:p, nil,
                "The work starts in January and goes on for the whole year, as agreed" <> _},
               {:bullets, ["Pay rent", {"Buy milk", ["Full cream"]}]},
               {:p, %{"textAlign" => "center"}, "A line in the middle."},
               {:p, nil,
                "This paragraph goes over the page break and does not stop at the bottom of the page."},
               {:p, nil, "There is a word broken at the end of this line, hyphenated here."},
               {:p, %{"textAlign" => "right"}, "22 December 2026"},
               {:p, %{"indent" => 2}, "An indented note sits here."}
             ] = Enum.map(blocks, &pdf_summary/1)
    end

    test "PDF numbered lists keep their numbers and a plain first line is not the title" do
      pages = [
        pdf_page([
          {"Steps to follow today.", 72, 100, 11, 200},
          {"3) Third", 72, 128, 11, 120},
          {"4) Fourth", 72, 142, 11, 120},
          {"Done.", 72, 170, 11, 110}
        ])
      ]

      assert {:ok, %{title: "steps", blocks: blocks}} =
               Notepad.Import.Pdf.from_result(%{"pages" => pages}, "steps.pdf")

      assert [_, %{"type" => "orderedList", "attrs" => %{"start" => 3}} = list, _] = blocks
      assert length(list["content"]) == 2

      assert Notepad.Import.Pdf.from_result(%{"pages" => [pdf_page([])]}, "x.pdf") ==
               {:error, :no_text}
    end

    test "PDF short lines are headings only where text of their own follows" do
      long = "The harbour model is built, tested and handed over in three parts by the team here."

      pages = [
        pdf_page([
          {"Port guide", 72, 72, 20, 200},
          {"IMPLEMENTATION GUIDE", 72, 110, 11, 220},
          {"1. Overview", 72, 140, 14, 160},
          {long, 72, 165, 11, 540},
          {long, 72, 179, 11, 540},
          {"2. What is built", 72, 207, 11, 160},
          {"• A tide reader", 72, 235, 11, 160},
          {"• A berth planner", 72, 249, 11, 170},
          {"Internal use only", 72, 277, 11, 160},
          {"3. Contact", 72, 310, 14, 160},
          {"Phone: 044 1234 5678", 72, 335, 11, 190},
          {long, 72, 363, 11, 540},
          {long, 72, 377, 11, 540}
        ])
      ]

      assert {:ok, %{title: "Port guide", blocks: blocks}} =
               Notepad.Import.Pdf.from_result(%{"pages" => pages}, "x.pdf")

      headings = for {:h, _, text} <- Enum.map(blocks, &pdf_summary/1), do: text
      assert headings == ["IMPLEMENTATION GUIDE", "1. Overview", "2. What is built", "3. Contact"]
    end
  end

  describe "refused" do
    test "a file type OSNotepad cannot read", %{user: user, dir: dir} do
      path = write(dir, "notes.txt", "hello")
      assert {:error, message} = import_path(user, path)
      assert message =~ "PDF, Word"
    end

    test "an empty file", %{user: user, dir: dir} do
      assert {:error, "This file is empty."} = import_path(user, write(dir, "e.csv", ""))
    end

    test "a file whose content does not match its name", %{user: user, dir: dir} do
      assert {:error, message} = import_path(user, write(dir, "fake.docx", "just text"))
      assert message =~ "not a Word file"
      assert {:error, _} = import_path(user, write(dir, "fake.pdf", "just text"))
      assert {:error, _} = import_path(user, write(dir, "bin.csv", <<1, 0, 2>>))

      xlsx_named_docx = zip([{"xl/workbook.xml", "<workbook/>"}])
      assert {:error, _} = import_path(user, write(dir, "wrong.docx", xlsx_named_docx))
    end

    test "a file over 20 MB", %{user: user, dir: dir} do
      path = write(dir, "big.csv", :binary.copy("a", Import.max_bytes() + 1))
      assert {:error, message} = import_path(user, path)
      assert message =~ "too large"
    end

    test "XML with a DOCTYPE (entity expansion)", %{user: user, dir: dir} do
      document = """
      <?xml version="1.0"?>
      <!DOCTYPE lol [<!ENTITY a "aaaaaaaaaa"><!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;">]>
      <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
      <w:body><w:p><w:r><w:t>&b;</w:t></w:r></w:p></w:body></w:document>
      """

      path = write(dir, "lol.docx", zip([{"word/document.xml", document}]))
      assert {:error, message} = import_path(user, path)
      assert message =~ "could not be read"
    end

    test "more pictures than a note can hold", %{user: user, dir: dir} do
      note = rich_note(user)
      path = export_file(user, note, :docx, dir)
      limit = Application.fetch_env!(:notepad, :max_note_pictures)
      Application.put_env(:notepad, :max_note_pictures, 0)
      on_exit(fn -> Application.put_env(:notepad, :max_note_pictures, limit) end)

      assert {:error, "A note can hold at most 0 pictures."} = import_path(user, path)
    end

    test "a part that unpacks to more than the limit", %{user: user, dir: dir} do
      bomb = "<w:document>" <> :binary.copy(" ", 21_000_000) <> "</w:document>"
      path = write(dir, "bomb.docx", zip([{"word/document.xml", bomb}]))
      assert File.stat!(path).size < 1_000_000
      assert {:error, _} = import_path(user, path)
    end

    test "nothing is saved or logged when an import fails", %{user: user, dir: dir} do
      before = Repo.aggregate(Notes.Note, :count)
      {:error, _} = import_path(user, write(dir, "fake.xlsx", "nope"))
      assert Repo.aggregate(Notes.Note, :count) == before
      refute Repo.exists?(from e in Entry, where: e.action == "note_import")
    end
  end

  describe "Notes.import_note/4" do
    test "pictures that are not images are left out", %{user: user} do
      content = %{
        "type" => "doc",
        "content" => [
          para("text"),
          %{"type" => "image", "attrs" => %{"src" => "import:good"}},
          %{"type" => "image", "attrs" => %{"src" => "import:bad"}}
        ]
      }

      images = [
        %{key: "good", filename: "picture", data: @png},
        %{key: "bad", filename: "picture", data: "<svg onload=alert(1)>"}
      ]

      assert {:ok, note} =
               Notes.import_note(user, %{"title" => "Pics", "content" => content}, images, %{
                 file: "pics.docx",
                 format: "docx"
               })

      assert [src] = srcs(note.content)
      assert src =~ ~r"^/notes/#{note.id}/assets/\d+$"
      assert {:ok, [_]} = Notes.list_assets(user, note.id)
    end

    test "a title that is too long is refused", %{user: user} do
      assert {:error, %Ecto.Changeset{}} =
               Notes.import_note(user, %{"title" => String.duplicate("x", 201)}, [], %{
                 file: "x.csv",
                 format: "csv"
               })
    end
  end

  defp pdf_page(lines) do
    %{
      "width" => 612,
      "height" => 792,
      "lines" =>
        for {text, x, y, size, right} <- lines do
          %{"text" => text, "x" => x, "right" => right, "y" => y, "size" => size}
        end
    }
  end

  defp pdf_summary(%{"type" => "heading"} = b), do: {:h, b["attrs"]["level"], pdf_text(b)}

  defp pdf_summary(%{"type" => "paragraph"} = b),
    do: {:p, b["attrs"], pdf_text(b)}

  defp pdf_summary(%{"type" => "bulletList"} = b) do
    items =
      for %{"content" => [para | nested]} <- b["content"] do
        case nested do
          [] -> pdf_text(para)
          [list] -> {pdf_text(para), elem(pdf_summary(list), 1)}
        end
      end

    {:bullets, items}
  end

  defp pdf_summary(b), do: b["type"]

  defp pdf_text(%{"content" => inlines}),
    do: Enum.map_join(inlines, &if(&1["type"] == "hardBreak", do: "\n", else: &1["text"]))

  defp pdf_text(_block), do: ""
end
