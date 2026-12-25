defmodule Notepad.ExportTest do
  use Notepad.DataCase, async: false
  @moduletag :capture_log

  doctest Notepad.Export.Files
  doctest Notepad.Export.Image

  import Ecto.Query
  alias Notepad.{Export, Notes, Repo}
  alias Notepad.Audit.Entry
  alias Notepad.Export.Files

  # A 2×1 PNG, enough for the size reader and both document formats.
  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAADUlEQVR4nGP4zwAE/wEHAAH/4iOeWQAAAABJRU5ErkJggg=="
       )

  setup do
    admin = admin_fixture(username: "admin")
    user = user_fixture(username: "uma")
    other = user_fixture(username: "kavya")
    %{admin: admin, user: user, other: other, dir: tmp_folder("export")}
  end

  defp export(actor, format, scope, dir),
    do: Export.export(actor, %{format: format, scope: scope, folder: dir})

  defp rich_note(user) do
    note = note_fixture(user, title: "Rent: Dec/Jan?", amount: "1234.50")
    {:ok, asset} = Notes.add_asset(user, note.id, %{filename: "dot.png", data: @png})

    text = fn t -> %{"type" => "text", "text" => t} end
    para = fn t -> %{"type" => "paragraph", "content" => [text.(t)]} end

    content = %{
      "type" => "doc",
      "content" => [
        %{"type" => "heading", "attrs" => %{"level" => 2}, "content" => [text.("Heading")]},
        %{
          "type" => "paragraph",
          "attrs" => %{"textAlign" => "center"},
          "content" => [
            %{"type" => "text", "text" => "bold", "marks" => [%{"type" => "bold"}]},
            text.(" வணக்கம் ₹ & <tag>")
          ]
        },
        %{
          "type" => "bulletList",
          "content" => [%{"type" => "listItem", "content" => [para.("one")]}]
        },
        %{
          "type" => "orderedList",
          "attrs" => %{"start" => 3},
          "content" => [%{"type" => "listItem", "content" => [para.("three")]}]
        },
        %{
          "type" => "taskList",
          "content" => [
            %{"type" => "taskItem", "attrs" => %{"checked" => true}, "content" => [para.("done")]}
          ]
        },
        %{"type" => "blockquote", "content" => [para.("quoted")]},
        %{"type" => "codeBlock", "content" => [text.("let x = 1\n  y")]},
        %{
          "type" => "table",
          "content" => [
            %{
              "type" => "tableRow",
              "content" => [%{"type" => "tableHeader", "content" => [para.("Head")]}]
            },
            %{
              "type" => "tableRow",
              "content" => [%{"type" => "tableCell", "content" => [para.("Cell")]}]
            }
          ]
        },
        %{"type" => "image", "attrs" => %{"src" => "/notes/#{note.id}/assets/#{asset.id}"}},
        %{"type" => "horizontalRule"}
      ]
    }

    {:ok, note} = Notes.update_note(user, note.id, %{"content" => content})
    note
  end

  defp unzip(path) do
    {:ok, entries} = :zip.unzip(String.to_charlist(path), [:memory])
    Map.new(entries, fn {name, data} -> {List.to_string(name), data} end)
  end

  defp unzip_binary(data) do
    {:ok, entries} = :zip.unzip(data, [:memory])
    Map.new(entries, fn {name, data} -> {List.to_string(name), data} end)
  end

  defp xml(data) do
    {doc, _} = data |> :binary.bin_to_list() |> :xmerl_scan.string(quiet: true)
    doc
  end

  defp xpath(doc, path), do: :xmerl_xpath.string(String.to_charlist(path), doc)

  defp text(node), do: node |> elem(4) |> List.to_string()

  defp last_export do
    Repo.one!(from e in Entry, where: e.action == "export", order_by: [desc: e.id], limit: 1)
  end

  describe "one note" do
    test "Word: named after the note, structure mapped", %{user: user, dir: dir} do
      note = rich_note(user)

      assert {:ok, %{path: path, count: 1, format: :docx}} =
               export(user, :docx, {:note, note.id}, dir)

      assert Path.basename(path) == "#{note.id} - Rent Dec-Jan.docx"
      assert File.ls!(dir) == [Path.basename(path)], "no .part file is left behind"

      parts = unzip(path)

      for name <- ~w([Content_Types].xml word/document.xml word/styles.xml word/numbering.xml
                     word/footer1.xml word/_rels/document.xml.rels docProps/core.xml) do
        assert Map.has_key?(parts, name), "#{name} is missing"
      end

      assert Enum.any?(Map.keys(parts), &String.starts_with?(&1, "word/media/"))

      doc = xml(parts["word/document.xml"])
      styles = for s <- xpath(doc, "//w:pStyle/@w:val"), do: to_string(elem(s, 8))
      assert "Title" in styles and "Heading2" in styles and "Code" in styles
      assert xpath(doc, "//w:jc[@w:val='center']") != []
      assert xpath(doc, "//w:numPr") |> length() == 2
      assert xpath(doc, "//w:tbl") |> length() == 1
      assert xpath(doc, "//w:drawing") |> length() == 1

      text = parts["word/document.xml"]
      assert text =~ "வணக்கம் ₹ &amp; &lt;tag&gt;"
      assert text =~ "☑"

      assert %{details: %{"format" => "docx", "count" => 1, "note" => id}} = last_export()
      assert id == note.id
    end

    test "Excel: laid out like the note, on a sheet named after it", %{user: user, dir: dir} do
      note = rich_note(user)
      assert {:ok, %{path: path}} = export(user, "xlsx", {:note, note.id}, dir)
      assert Path.extname(path) == ".xlsx"

      parts = unzip(path)
      assert [_] = parts["xl/workbook.xml"] |> xml() |> xpath("//sheet[@name='Rent Dec Jan']")

      sheet = xml(parts["xl/worksheets/sheet1.xml"])
      labels = for t <- xpath(sheet, "//c[starts-with(@r,'A')]/is/t/text()"), do: text(t)
      assert Enum.take(labels, 5) == ["Title", "Owner", "Amount (₹)", "Created", "Updated"]

      [amount] = xpath(sheet, "//c[@r='B3']/v/text()")
      assert amount |> text() |> Float.parse() == {1234.5, ""}
      assert [_] = xpath(sheet, "//c[@r='B4'][not(@t)]/v")

      all = for t <- xpath(sheet, "//is/t/text()"), do: text(t)
      assert "Heading" in all
      assert "• one" in all
      assert "3. three" in all
      assert "☑ done" in all
      assert "let x = 1" in all
      assert "Head" in all and "Cell" in all
      assert "[Picture]" in all
      assert Enum.any?(all, &(&1 =~ "வணக்கம் ₹ & <tag>"))

      assert xpath(sheet, "//mergeCell") != []
      assert [_] = xpath(sheet, "//pageSetup[@fitToWidth='1']")
      assert Map.has_key?(parts, "customXml/item1.xml")
    end

    test "Excel sheet names are ones Excel accepts" do
      alias Notepad.Export.Excel
      assert Excel.sheet_name("a[b]:c*d?e/f\\g") == "a b c d e f g"
      assert Excel.sheet_name("'quoted'") == "quoted"
      assert Excel.sheet_name("History") == "History note"
      assert Excel.sheet_name("   ") == "Note"
      assert String.length(Excel.sheet_name(String.duplicate("x", 40))) == 31
    end

    test "CSV: details, a blank row, then the content; formula-safe", %{user: user, dir: dir} do
      note = note_fixture(user, title: "=SUM(A1)", body: "-1 + 2\n@home", amount: "12.5")
      assert {:ok, %{path: path}} = export(user, :csv, {:note, note.id}, dir)
      assert Path.basename(path) == "#{note.id} - =SUM(A1).csv"

      data = File.read!(path)
      assert "\uFEFF" <> _ = data

      rows =
        data
        |> String.trim_leading("\uFEFF")
        |> Notepad.Export.CSV.parse_string(skip_headers: false)

      assert [
               ["Title", "'=SUM(A1)"],
               ["Owner", "uma"],
               ["Amount (₹)", "12.50"],
               ["Created", _],
               ["Updated", _],
               [""] | content
             ] = rows

      assert content == [["'-1 + 2"], ["'@home"]]
    end

    test "CSV: a table keeps one cell per column", %{user: user, dir: dir} do
      note = rich_note(user)
      assert {:ok, %{path: path}} = export(user, :csv, {:note, note.id}, dir)
      text = File.read!(path)
      assert text =~ "\r\nHead\r\nCell\r\n"
      assert text =~ "• one"
      assert text =~ "    quoted"
    end

    test "a note the actor cannot see is not found", %{user: user, other: other, dir: dir} do
      theirs = note_fixture(other, title: "private")

      assert {:error, "That note could not be found."} =
               export(user, :csv, {:note, theirs.id}, dir)

      assert {:error, _} = export(user, :csv, {:note, "nope"}, dir)
      assert File.ls!(dir) == []
    end
  end

  describe "several notes" do
    test "Word in a .zip, one file per note", %{user: user, dir: dir} do
      a = note_fixture(user, title: "Alpha")
      b = note_fixture(user, title: "Beta")
      note_fixture(user, title: "Not chosen")

      assert {:ok, %{path: path, count: 2}} = export(user, :docx, {:ids, [a.id, "#{b.id}"]}, dir)
      assert Path.basename(path) =~ ~r/^notepad-notes-.+-docx\.zip$/

      assert unzip(path) |> Map.keys() |> Enum.sort() ==
               Enum.sort(["#{a.id} - Alpha.docx", "#{b.id} - Beta.docx"])

      assert %{details: %{"count" => 2} = details} = last_export()
      refute Map.has_key?(details, "note")
    end

    test "Excel and CSV in a .zip, one file per note", %{user: user, dir: dir} do
      a = note_fixture(user, title: "Alpha")
      b = note_fixture(user, title: "Beta")

      assert {:ok, %{path: path, count: 2}} = export(user, :xlsx, :all, dir)
      assert Path.basename(path) =~ ~r/^notepad-notes-.+-xlsx\.zip$/
      books = unzip(path)

      assert books |> Map.keys() |> Enum.sort() ==
               Enum.sort(["#{a.id} - Alpha.xlsx", "#{b.id} - Beta.xlsx"])

      for {_name, book} <- books do
        sheet = book |> unzip_binary() |> Map.fetch!("xl/worksheets/sheet1.xml") |> xml()
        assert length(xpath(sheet, "//*[local-name()='row']")) == 6
      end

      assert {:ok, %{path: path, count: 2}} = export(user, :csv, {:ids, [a.id, b.id]}, dir)
      assert Path.basename(path) =~ ~r/^notepad-notes-.+-csv\.zip$/
      files = unzip(path)
      assert map_size(files) == 2

      for {_name, csv} <- files do
        assert csv |> String.trim_trailing("\r\n") |> String.split("\r\n") |> length() == 7
      end
    end

    test "all, with only one note, gives a plain file", %{user: user, dir: dir} do
      a = note_fixture(user, title: "Alpha")

      for format <- [:docx, :xlsx, :csv] do
        assert {:ok, %{path: path, count: 1}} = export(user, format, :all, dir)
        assert Path.basename(path) == "#{a.id} - Alpha.#{format}"
      end

      assert %{details: %{"note" => id}} = last_export()
      assert id == a.id
    end

    test "one selected note is named after the note", %{user: user, dir: dir} do
      a = note_fixture(user, title: "Alpha")
      assert {:ok, %{path: path}} = export(user, :xlsx, {:ids, [a.id]}, dir)
      assert Path.basename(path) == "#{a.id} - Alpha.xlsx"
    end

    test "forged IDs export nothing of other people's", %{user: user, other: other, dir: dir} do
      mine = note_fixture(user, title: "Mine")
      theirs = note_fixture(other, title: "Theirs")

      assert {:ok, %{count: 1, path: path}} =
               export(user, :csv, {:ids, [mine.id, theirs.id, "x"]}, dir)

      refute File.read!(path) =~ "Theirs"

      assert {:error, "There are no notes to export."} =
               export(user, :csv, {:ids, [theirs.id]}, dir)
    end

    test "all: an Admin gets every note, a User their own", ctx do
      note_fixture(ctx.user, title: "U1")
      note_fixture(ctx.other, title: "K1")
      note_fixture(ctx.admin, title: "A1")

      assert {:ok, %{count: 3}} = export(ctx.admin, :xlsx, :all, ctx.dir)
      assert {:ok, %{count: 1}} = export(ctx.user, :xlsx, :all, tmp_folder("export-user"))
    end

    test "two exports in a row never overwrite", %{user: user, dir: dir} do
      a = note_fixture(user, title: "Alpha")
      {:ok, %{path: p1}} = export(user, :csv, {:note, a.id}, dir)
      {:ok, %{path: p2}} = export(user, :csv, {:note, a.id}, dir)
      assert Path.basename(p2) == "#{a.id} - Alpha (2).csv"
      assert p1 != p2
    end
  end

  describe "checks" do
    test "an unknown format or a bad folder is refused", %{user: user, dir: dir} do
      note_fixture(user)
      assert {:error, "Choose PDF, Word, Excel or CSV."} = export(user, "exe", :all, dir)
      assert {:error, _} = export(user, :csv, :all, "relative/path")
    end

    test "the working folder has OSNotepad's name, is private, and is never shared" do
      dirs = [first, second] = [Files.temp_dir(), Files.temp_dir()]
      on_exit(fn -> Enum.each(dirs, &File.rm_rf!/1) end)

      # Uninstalling finds folders left by a crash by this name.
      assert Path.basename(first) =~ ~r/\AOSNotepad-export-[0-9a-f]{16}\z/
      assert first != second

      if match?({:unix, _}, :os.type()) do
        assert Bitwise.band(File.stat!(first).mode, 0o777) == 0o700
      end
    end

    test "file names are safe on every system" do
      assert Files.note_name(4, "a/b\\c:d*e?f\"g<h>i|j", "pdf") == "4 - a-b-cdefghi-j.pdf"
      assert Files.note_name(5, "\u202Eevil\u0007", "txt") == "5 - evil.txt"
      assert Files.note_name(6, "தமிழ் குறிப்பு", "docx") == "6 - தமிழ் குறிப்பு.docx"
      assert String.length(Files.note_name(7, String.duplicate("x", 300), "pdf")) <= 92
    end

    test "a long title in any script fits in a file name", %{user: user, dir: dir} do
      title = String.duplicate("தமிழ்நாடு வாடகை ரசீது ", 8) |> String.trim()
      assert byte_size(title) > 400
      name = Files.note_name(123_456_789, title, "docx")
      assert byte_size(name) <= 255 - byte_size(" (99).part")
      assert String.valid?(name)

      # Cut between letters, not inside one.
      "123456789 - " <> cut = String.replace_suffix(name, ".docx", "")
      assert String.starts_with?(title, cut)
      assert String.graphemes(cut) == Enum.take(String.graphemes(title), String.length(cut))

      note = note_fixture(user, title: title)
      assert {:ok, %{path: first}} = export(user, :csv, {:note, note.id}, dir)
      assert {:ok, %{path: second}} = export(user, :csv, {:note, note.id}, dir)
      assert File.exists?(first) and String.ends_with?(second, " (2).csv")

      other = note_fixture(user, title: title)
      assert {:ok, %{count: 2}} = export(user, :csv, {:ids, [note.id, other.id]}, dir)
    end
  end

  describe "PDF" do
    # Left out by test_helper.exs when the PDF tool is not built.
    @describetag :pdf_tool

    test "one note, with Tamil text, a table and an image", %{user: user, dir: dir} do
      note = rich_note(user)
      assert {:ok, %{path: path}} = export(user, :pdf, {:note, note.id}, dir)
      assert Path.basename(path) == "#{note.id} - Rent Dec-Jan.pdf"
      assert "%PDF" <> _ = File.read!(path)

      if pdftotext = System.find_executable("pdftotext") do
        {text, 0} = System.cmd(pdftotext, [path, "-"])
        assert text =~ "வணக்கம்"
        assert text =~ "Heading"
      end
    end

    test "several notes in a .zip", %{user: user, dir: dir} do
      a = note_fixture(user, title: "Alpha")
      b = note_fixture(user, title: "Beta")
      assert {:ok, %{path: path, count: 2}} = export(user, :pdf, :all, dir)

      files = unzip(path)
      assert Map.keys(files) |> Enum.sort() == ["#{a.id} - Alpha.pdf", "#{b.id} - Beta.pdf"]
      assert Enum.all?(files, fn {_, data} -> String.starts_with?(data, "%PDF") end)
    end
  end
end
