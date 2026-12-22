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

  describe "a file Notepad exported comes back as it was" do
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

    test "CSV: Notepad's older one-row layout", %{user: user, dir: dir} do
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

    test "PDF text is put back into paragraphs and lists" do
      text =
        "Monthly report for the house on the main road near the temple\n" <>
          "and the school.\n\nTo do:\n• Pay rent\n• Buy milk\n\n1. First\n2. Second\n"

      blocks = Notepad.Import.Pdf.page(text)
      assert [%{"type" => "paragraph"} = p, _, bullets, numbers] = blocks
      assert Enum.map_join(p["content"], & &1["text"]) =~ "temple and the school."
      assert %{"type" => "bulletList", "content" => [_, _]} = bullets
      assert %{"type" => "orderedList", "content" => [_, _]} = numbers
    end
  end

  describe "refused" do
    test "a file type Notepad cannot read", %{user: user, dir: dir} do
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
end
