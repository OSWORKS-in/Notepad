defmodule NotepadWeb.NotesLiveTest do
  use NotepadWeb.ConnCase

  import Ecto.Query
  import Phoenix.LiveViewTest
  alias Notepad.{Notes, Repo}
  alias Notepad.Audit.Entry
  alias Notepad.Notes.{Content, Note}

  # What the editor hook sends after a pause in typing.
  defp autosave(view, key, params) do
    params = Map.merge(%{"key" => to_string(key), "title" => ""}, params)
    view |> element("#rt-#{key}") |> render_hook("autosave", params)
  end

  # The key of the editor on screen. The browser draws the title and the text
  # afresh only when it changes.
  defp editor_key(view) do
    [key] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("[data-rt-root]")
      |> LazyHTML.attribute("data-key")

    key
  end

  defp note_updates(note_id) do
    Repo.all(
      from e in Entry, where: e.action == "note_update" and e.note_id == ^note_id, order_by: e.id
    )
  end

  defp row_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#notes > [id^='notes-']:not(#notes-empty)")
    |> LazyHTML.attribute("id")
  end

  describe "signed out" do
    test "is sent to sign in", %{conn: conn} do
      user_fixture()
      assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/")
    end
  end

  describe "a User" do
    setup :signed_in_user

    test "sees their own notes, not other people's, and no amounts (FR-07, FR-09)", %{
      conn: conn,
      user: user
    } do
      mine = note_fixture(user, title: "My note", amount: "0.10")
      note_fixture(user, title: "Second", amount: "0.20")
      theirs = note_fixture(user_fixture(), title: "Not mine")

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#notes-#{mine.id}", "My note")
      refute has_element?(view, "#notes-#{theirs.id}")
      # Amounts are hidden at the client's request (18 Dec 2026): no box, no totals.
      refute has_element?(view, "#totals")
      refute has_element?(view, "#grand-total")
      refute has_element?(view, ".note-row-amount")
      assert has_element?(view, "#note-count", "2")
    end

    test "shows the empty state", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#notes-empty")
      assert has_element?(view, "#editor-empty-wrap #editor-empty")
      refute has_element?(view, "#theme-switch")
    end

    test "the keyboard shortcuts have what they act on, with no note open", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#notes-screen[phx-hook]")
      assert has_element?(view, "#search-q")
      assert has_element?(view, "#new-note")
    end

    test "search narrows the list (FR-10)", %{conn: conn, user: user} do
      a = note_fixture(user, title: "Electricity bill")
      b = note_fixture(user, title: "Groceries", body: "rice and dal")

      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#search-form") |> render_change(%{"q" => "DAL"})

      assert_patch(view, ~p"/?q=DAL")
      assert has_element?(view, "#notes-#{b.id}")
      refute has_element?(view, "#notes-#{a.id}")
    end

    test "pages through many notes", %{conn: conn, user: user} do
      for i <- 1..51, do: note_fixture(user, title: "n#{i}")

      {:ok, view, _html} = live(conn, ~p"/")

      assert length(row_ids(view)) == 50

      view |> element("#next-page") |> render_click()
      assert_patch(view, ~p"/?page=2")

      assert length(row_ids(view)) == 1
    end

    test "creates a note by autosave once there is something in it (FR-06)", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/notes/new")
      assert has_element?(view, "#rt-new[data-rt-root]")
      refute has_element?(view, "#save-note")

      refute has_element?(view, "#note_amount")

      autosave(view, "new", %{"title" => "  ", "content" => Content.from_text(" \n ")})
      assert_reply(view, %{status: "empty"})
      assert Repo.all(Note) == []

      # An amount sent by an old client is ignored, not saved.
      autosave(view, "new", %{
        "title" => "Milk",
        "amount" => "54.50",
        "content" => Content.from_text("2 litres")
      })

      assert_reply(view, %{status: "saved"})

      assert [%Note{id: id, title: "Milk", body: "2 litres", amount_paise: nil, owner_id: owner}] =
               Repo.all(Note)

      assert owner == user.id

      # The note stays open beside the list, which now shows it; the editor
      # keeps its key so the text being typed is not replaced.
      assert_patch(view, ~p"/notes/#{id}")
      assert has_element?(view, "#notes-#{id}.note-row[aria-current=true]", "Milk")
      assert has_element?(view, "#rt-new")
    end

    test "a new note without a title is saved as Untitled note", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/notes/new")

      autosave(view, "new", %{"content" => Content.from_text("Call the bank")})
      assert_reply(view, %{status: "saved", title: "Untitled note"})

      assert [%Note{id: id, title: "Untitled note", body: "Call the bank"}] = Repo.all(Note)
      assert_patch(view, ~p"/notes/#{id}")

      # The title field is still empty, so the next save has no title either.
      autosave(view, "new", %{"content" => Content.from_text("Call the bank at ten")})
      assert_reply(view, %{status: "saved", title: "Untitled note"})

      assert [%Note{id: ^id, title: "Untitled note", body: "Call the bank at ten"}] =
               Repo.all(Note)

      autosave(view, "new", %{
        "title" => "Bank",
        "content" => Content.from_text("Call the bank at ten")
      })

      assert_reply(view, %{status: "saved", title: "Bank"})
      assert [%Note{id: ^id, title: "Bank"}] = Repo.all(Note)
    end

    test "a new note with only a divider is saved, one with an empty list is not", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/notes/new")

      item = %{"type" => "taskItem", "content" => [%{"type" => "paragraph"}]}
      list = %{"type" => "taskList", "content" => [item]}
      autosave(view, "new", %{"content" => %{"type" => "doc", "content" => [list]}})
      assert_reply(view, %{status: "empty"})
      assert Repo.all(Note) == []

      rule = %{"type" => "horizontalRule"}
      autosave(view, "new", %{"content" => %{"type" => "doc", "content" => [rule]}})
      assert_reply(view, %{status: "saved"})
      assert [%Note{title: "Untitled note"}] = Repo.all(Note)
    end

    test "a note whose title was cleared keeps its last title", %{conn: conn, user: user} do
      note = note_fixture(user, %{title: "Rent", body: "June"})
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")

      autosave(view, note.id, %{"title" => " ", "content" => Content.from_text("July")})
      assert_reply(view, %{status: "saved", title: "Rent"})
      assert %Note{title: "Rent", body: "July"} = Repo.get!(Note, note.id)
      refute has_element?(view, "#title-error")
    end

    test "New note after a new note was saved starts with an empty editor", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/notes/new")

      autosave(view, "new", %{"title" => "First", "content" => Content.from_text("First text")})
      assert_reply(view, %{status: "saved"})
      first = Repo.get_by!(Note, title: "First")
      assert_patch(view, ~p"/notes/#{first.id}")

      # Another key: with the same one the browser would keep showing the
      # first note's title and text, and save them again as a second note.
      view |> element("#new-note") |> render_click()
      assert_patch(view, ~p"/notes/new")
      second_key = editor_key(view)
      assert second_key != "new"
      refute has_element?(view, "#rt-new")
      assert has_element?(view, "textarea#note_title", ~r/^\s*$/)
      # Without this the title keeps the old text while the cursor is in it.
      assert has_element?(view, "textarea#note_title[phx-patch-focused]")
      assert has_element?(view, "#rt-content-#{second_key}", ~r/^\s*$/)

      autosave(view, second_key, %{"title" => "Second"})
      assert_reply(view, %{status: "saved"})
      second = Repo.get_by!(Note, title: "Second")
      assert_patch(view, ~p"/notes/#{second.id}")
      assert second.body == ""
      assert %Note{title: "First", body: "First text"} = Repo.get!(Note, first.id)

      # The next one in a row starts afresh too.
      view |> element("#new-note") |> render_click()
      assert_patch(view, ~p"/notes/new")
      assert editor_key(view) not in ["new", second_key]
      assert Repo.aggregate(Note, :count) == 2
    end

    test "an unsaved new note stays as it is while searching, or on New note again", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/notes/new")

      view |> element("#search-form") |> render_change(%{"q" => "groc"})
      assert_patch(view, ~p"/notes/new?q=groc")
      assert editor_key(view) == "new"

      view |> element("#new-note") |> render_click()
      assert_patch(view, ~p"/notes/new?q=groc")
      assert editor_key(view) == "new"
    end

    test "autosave keeps an amount stored before it was hidden", %{conn: conn, user: user} do
      note = note_fixture(user, title: "Rent", amount: "1200")
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")

      autosave(view, note.id, %{"title" => "Rent paid"})
      assert_reply(view, %{status: "saved"})

      assert %Note{title: "Rent paid", amount_paise: 120_000} = Repo.get!(Note, note.id)
    end

    test "autosaves edits and deletes their note", %{conn: conn, user: user} do
      note = note_fixture(user, title: "Old")
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")
      key = to_string(note.id)

      autosave(view, key, %{"title" => "New"})
      assert_reply(view, %{status: "saved", saved_at: _})
      assert Repo.get!(Note, note.id).title == "New"
      assert has_element?(view, "#notes-#{note.id}", "New")

      # The save and its Activity entry are written together (FR-12);
      # leaving the note adds nothing.
      assert [entry] = note_updates(note.id)
      assert entry.details["title"] == %{"old" => "Old", "new" => "New"}
      view |> element("#close-editor") |> render_click()
      assert [_] = note_updates(note.id)

      view |> element("#notes-#{note.id}.note-row") |> render_click()
      view |> element("#delete-note") |> render_click()
      assert has_element?(view, "#delete-dialog")
      view |> element("#confirm-delete") |> render_click()
      assert_patch(view, ~p"/")
      refute Repo.get(Note, note.id)
      refute has_element?(view, "#notes-#{note.id}")
      refute has_element?(view, "#note-editor")
    end

    test "a save from an editor that was replaced is ignored", %{conn: conn, user: user} do
      note = note_fixture(user, title: "Rent")
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")

      view
      |> element("#rt-#{note.id}")
      |> render_hook("autosave", %{"key" => "999", "title" => "Hijack", "amount" => ""})

      assert_reply(view, %{status: "stale"})
      assert Repo.get!(Note, note.id).title == "Rent"
    end

    test "a save that lost a race reports the conflict", %{conn: conn, user: user} do
      note = note_fixture(user, title: "Rent")
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")

      {:ok, _} = Notes.update_note(user, note.id, %{"title" => "Rent (elsewhere)"})

      autosave(view, to_string(note.id), %{"title" => "Rent (here)"})
      assert_reply(view, %{status: "conflict", by: _})
      assert has_element?(view, "#conflict-banner")
      assert Repo.get!(Note, note.id).title == "Rent (elsewhere)"

      view |> element("#load-theirs") |> render_click()
      refute has_element?(view, "#conflict-banner")
      assert has_element?(view, "textarea#note_title", "Rent (elsewhere)")
    end

    test "a note with odd structure from the editor is repaired and saved, not refused",
         %{conn: conn, user: user} do
      note = note_fixture(user, title: "Table")
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")

      odd = %{
        "type" => "doc",
        "content" => [
          %{
            "type" => "heading",
            "attrs" => %{"level" => 5},
            "content" => [%{"type" => "text", "text" => "Big"}]
          },
          %{
            "type" => "table",
            "content" => [
              %{
                "type" => "tableRow",
                "content" => [
                  %{"type" => "tableCell", "content" => [%{"type" => "text", "text" => "cell"}]}
                ]
              }
            ]
          },
          %{
            "type" => "paragraph",
            "content" => [
              %{"type" => "text", "text" => ""},
              %{
                "type" => "text",
                "text" => "red",
                "marks" => [%{"type" => "textStyle", "attrs" => %{"color" => "rgb(255, 0, 0)"}}]
              }
            ]
          }
        ]
      }

      autosave(view, to_string(note.id), %{"title" => "Table", "content" => odd})
      assert_reply(view, %{status: "saved"})

      saved = Repo.get!(Note, note.id)
      assert saved.body =~ "cell"
      assert saved.body =~ "red"
    end

    @tag :capture_log
    test "a refused save says why, never a generic message", %{conn: conn, user: user} do
      note = note_fixture(user, title: "Long")
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")

      long = Content.from_text(String.duplicate("a", Content.max_bytes() + 10))
      autosave(view, to_string(note.id), %{"title" => "Long", "content" => long})

      assert_reply(view, %{status: "invalid", message: message})
      assert message =~ "too long to save (2.1 MB; the limit is 2 MB)"
      refute message =~ "please check the note"
      assert Repo.get!(Note, note.id).body == note.body
    end

    test "opens a note beside the list and keeps it open while searching", %{
      conn: conn,
      user: user
    } do
      a = note_fixture(user, title: "Rent", body: "December")
      b = note_fixture(user, title: "Groceries")

      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#editor-empty")
      refute has_element?(view, "#note-editor")

      view |> element("#notes-#{a.id}.note-row") |> render_click()
      assert_patch(view, ~p"/notes/#{a.id}")
      assert has_element?(view, "#notes-#{a.id}.note-row[aria-current=true]")
      assert has_element?(view, "#notes-#{b.id}")
      assert has_element?(view, "textarea#note_title", ~r/^\s*Rent\s*$/)
      assert has_element?(view, "#rt-content-#{a.id}", "December")

      view |> element("#search-form") |> render_change(%{"q" => "groc"})
      assert_patch(view, ~p"/notes/#{a.id}?q=groc")
      refute has_element?(view, "#notes-#{a.id}")
      assert has_element?(view, "#rt-#{a.id}")

      view |> element("#notes-#{b.id}.note-row") |> render_click()
      assert_patch(view, ~p"/notes/#{b.id}?q=groc")
      assert has_element?(view, "textarea#note_title", "Groceries")
    end

    test "has the formatting toolbar", %{conn: conn, user: user} do
      note = note_fixture(user, title: "Rent")
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")

      for cmd <- ~w(undo bold italic underline strikeThrough ul ol task table image hr) do
        assert has_element?(view, "#rt-toolbar-#{note.id} [data-cmd=#{cmd}]")
      end

      assert has_element?(view, "#rt-toolbar-#{note.id} [data-cmd=color]")
      assert has_element?(view, "#rt-toolbar-#{note.id} [data-cmd=highlight]")

      # On a narrow editor the Insert and Clear buttons move into More.
      more = "#rt-toolbar-#{note.id} .rt-more"
      assert has_element?(view, "#{more} [data-menu=more]")

      for cmd <- ~w(table rowAbove deleteTable image hr clear) do
        assert has_element?(view, "#{more} [data-rt-menu] [data-cmd=#{cmd}]")
      end
    end

    test "Close returns to the list", %{conn: conn, user: user} do
      note = note_fixture(user, title: "Rent")
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")

      view |> element("#close-editor") |> render_click()
      assert_patch(view, ~p"/")
      refute has_element?(view, "#note-form")
      refute has_element?(view, "#notes-#{note.id}.note-row[aria-current=true]")
    end

    test "opening someone else's note by URL is refused (FR-08, AT-04)", %{conn: conn} do
      other = note_fixture(user_fixture(), title: "Secret")

      assert {:error, {:live_redirect, %{to: "/", flash: flash}}} =
               live(conn, ~p"/notes/#{other.id}")

      assert flash["error"]
    end

    test "a forged save naming someone else's note or owner changes only their own note (AT-04)",
         %{conn: conn, user: user} do
      other_user = user_fixture()
      theirs = note_fixture(other_user, title: "Not mine")
      mine = note_fixture(user, title: "Mine")

      {:ok, view, _html} = live(conn, ~p"/notes/#{mine.id}")

      autosave(view, to_string(mine.id), %{
        "id" => theirs.id,
        "owner_id" => other_user.id,
        "title" => "Changed",
        "body" => "planted body"
      })

      assert_reply(view, %{status: "saved"})
      assert Repo.get!(Note, theirs.id).title == "Not mine"
      assert %Note{title: "Changed", owner_id: owner_id, body: body} = Repo.get!(Note, mine.id)
      assert owner_id == user.id
      # The body is derived from the content on the server, never taken as sent.
      refute body == "planted body"

      {:ok, view, _html} = live(conn, ~p"/notes/new")
      autosave(view, "new", %{"owner_id" => other_user.id, "title" => "Planted"})
      assert_reply(view, %{status: "saved"})
      assert Repo.get_by!(Note, title: "Planted").owner_id == user.id
    end

    test "cannot see the admin menu or pages", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      refute has_element?(view, "#nav-users")

      for path <- [~p"/admin/users", ~p"/admin/activity", ~p"/admin/backup"] do
        assert {:error, {:redirect, %{to: "/"}}} = live(conn, path)
      end
    end

    test "exports their notes to CSV (FR-18)", %{conn: conn, user: user} do
      note_fixture(user, title: "Export me")
      dir = tmp_folder("live-export")

      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#export-toggle") |> render_click()
      view |> form("#export-form", export: %{folder: dir, format: "csv"}) |> render_submit()

      assert render_async(view) =~ "Exported 1 note"
      assert [file] = File.ls!(dir)
      assert file =~ ~r/\.csv$/
    end

    # "Copy as path" in Windows File Explorer puts quotes around the path.
    test "exports to a folder pasted with quotes", %{conn: conn, user: user} do
      note_fixture(user, title: "Export me")
      dir = tmp_folder("live-export-quoted")

      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#export-toggle") |> render_click()

      view
      |> form("#export-form", export: %{folder: ~s("#{dir}"), format: "csv"})
      |> render_submit()

      render_async(view)
      assert [file] = File.ls!(dir)
      assert file =~ ~r/\.csv$/
    end

    test "exports the open note on its own", %{conn: conn, user: user} do
      note = note_fixture(user, title: "Just this")
      note_fixture(user, title: "Not this")
      dir = tmp_folder("live-export-one")

      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")
      view |> element("#export-note") |> render_click()
      assert has_element?(view, "#export-scope", "open note")
      assert has_element?(view, "#export-format-xlsx")

      view
      |> form("#export-form", export: %{folder: dir, format: "docx"})
      |> render_submit()

      assert render_async(view) =~ "Exported 1 note"
      assert File.ls!(dir) == ["#{note.id} - Just this.docx"]
    end

    test "the topbar Export saves the open note as one file", %{conn: conn, user: user} do
      note = note_fixture(user, title: "Open one")
      _other = note_fixture(user, title: "Another one")
      dir = tmp_folder("live-export-topbar")

      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")
      view |> element("#export-toggle") |> render_click()
      assert has_element?(view, "#export-scope", "open note")

      view |> element("#export-form") |> render_change(%{export: %{format: "xlsx"}})
      assert has_element?(view, "#export-result", "One Excel workbook")

      view
      |> form("#export-form", export: %{folder: dir, format: "csv"})
      |> render_submit()

      assert render_async(view) =~ "Exported 1 note"
      assert File.ls!(dir) == ["#{note.id} - Open one.csv"]
    end

    test "with no note open, the topbar Export saves every note as a .zip",
         %{conn: conn, user: user} do
      note_fixture(user, title: "Alpha")
      note_fixture(user, title: "Beta")
      dir = tmp_folder("live-export-all")

      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#export-toggle") |> render_click()
      assert has_element?(view, "#export-scope", "all your notes")

      for format <- ~w(pdf docx xlsx csv) do
        assert has_element?(view, "#export-format-#{format}")
      end

      view |> element("#export-form") |> render_change(%{export: %{format: "xlsx"}})
      assert has_element?(view, "#export-result", ".zip")

      view
      |> form("#export-form", export: %{folder: dir, format: "xlsx"})
      |> render_submit()

      assert render_async(view) =~ "Exported 2 notes"
      assert [file] = File.ls!(dir)
      assert file =~ ~r/^notepad-notes-.+-xlsx\.zip$/
    end

    test "imports one CSV file as a new note and opens it", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#import-toggle") |> render_click()
      assert has_element?(view, "#import-panel")
      assert has_element?(view, "#import-drop")
      assert has_element?(view, "#import-submit[disabled]")

      file =
        file_input(view, "#import-form", :import, [
          %{name: "people.csv", content: "Name,Age\r\nAsha,30\r\n", type: "text/csv"}
        ])

      render_upload(file, "people.csv")
      assert has_element?(view, "#import-file", "people.csv")
      refute has_element?(view, "#import-submit[disabled]")

      view |> form("#import-form") |> render_submit()
      html = render_async(view)
      assert html =~ "Imported “people” as a new note."

      note = Repo.one!(from n in Note, where: n.title == "people")
      assert_patch(view, ~p"/notes/#{note.id}")
      refute has_element?(view, "#import-panel")
      assert note.body =~ "Asha"
    end

    test "a file that cannot be imported shows why, in the sheet", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#import-toggle") |> render_click()

      file =
        file_input(view, "#import-form", :import, [
          %{name: "fake.docx", content: "not a zip", type: "application/octet-stream"}
        ])

      render_upload(file, "fake.docx")
      view |> form("#import-form") |> render_submit()
      render_async(view)

      assert has_element?(view, "#import-panel #import-error", "not a Word file")
      refute Repo.exists?(from n in Note, where: n.title == "fake")
    end

    test "only PDF, Word, Excel and CSV files can be chosen", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#import-toggle") |> render_click()

      file =
        file_input(view, "#import-form", :import, [
          %{name: "run.exe", content: "MZ", type: "application/octet-stream"}
        ])

      assert {:error, [[_ref, :not_accepted]]} = render_upload(file, "run.exe")
    end

    test "notes in the list have no tick boxes and there is no selection bar",
         %{conn: conn, user: user} do
      note = note_fixture(user, title: "Alpha")
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#notes-#{note.id}")
      refute has_element?(view, "#notes input[type=checkbox]")
      refute has_element?(view, "#select-note-#{note.id}")
      refute has_element?(view, "#selection-bar")
    end
  end

  describe "an Admin" do
    setup :signed_in_admin

    test "sees everyone's notes with the owner (FR-07)", %{conn: conn} do
      someone = user_fixture(username: "kavya")
      note = note_fixture(someone, title: "Kavya's note")

      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#notes-#{note.id}", "kavya")
      assert has_element?(view, "#nav-users")
    end

    test "can edit anyone's note", %{conn: conn} do
      note = note_fixture(user_fixture(), title: "Typo")
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")
      autosave(view, to_string(note.id), %{"title" => "Fixed"})
      assert_reply(view, %{status: "saved"})

      assert {:ok, %{title: "Fixed"}} =
               Notes.get_note(Repo.get!(Notepad.Accounts.User, note.owner_id), note.id)
    end
  end

  describe "the note side panel" do
    setup :signed_in_user

    test "opens, closes and switches tabs", %{conn: conn, user: user} do
      note =
        note_fixture(user, title: "Plan")
        |> then(fn n ->
          {:ok, n} =
            Notes.update_note(user, n.id, %{
              "content" => %{
                "type" => "doc",
                "content" => [
                  %{
                    "type" => "heading",
                    "attrs" => %{"level" => 1},
                    "content" => [%{"type" => "text", "text" => "Goals"}]
                  },
                  %{
                    "type" => "paragraph",
                    "content" => [%{"type" => "text", "text" => "one two"}]
                  }
                ]
              }
            })

          n
        end)

      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")
      # Closed until the user opens it with the panel button.
      assert has_element?(view, "#note-panel[hidden]")
      view |> element("#panel-toggle") |> render_click()
      assert has_element?(view, "#note-panel:not([hidden])")
      assert has_element?(view, "#outline", "Goals")
      # Outline, Info and History only: no Images tab.
      assert has_element?(view, "#panel-tab-outline")
      refute has_element?(view, "#panel-tab-assets")

      view |> element("#panel-tab-info") |> render_click()
      assert has_element?(view, "#panel-tab-info[aria-selected=true]")
      assert has_element?(view, "#stat-words", "3")
      assert has_element?(view, "#fact-created", user.username)

      view |> element("#panel-tab-history") |> render_click()
      assert has_element?(view, "#versions li[id^=versions-]")

      view |> element("#panel-toggle") |> render_click()
      assert has_element?(view, "#note-panel[hidden]")
      view |> element("#panel-toggle") |> render_click()
      assert has_element?(view, "#note-panel:not([hidden])")
    end

    test "stays open on the next note once the user opened it", %{conn: conn, user: user} do
      note = note_fixture(user, title: "Plan")
      conn = Plug.Test.put_req_cookie(conn, "np_panel", "open")
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")
      assert has_element?(view, "#note-panel:not([hidden])")
    end

    test "starts closed with no remembered choice, or an unknown one",
         %{conn: conn, user: user} do
      note = note_fixture(user, title: "Plan")
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")
      assert has_element?(view, "#note-panel[hidden]")

      conn = Plug.Test.put_req_cookie(conn, "np_panel", "weird")
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")
      assert has_element?(view, "#note-panel[hidden]")
    end

    test "pins and stars are personal; pinned first is a sort the user picks",
         %{conn: conn, user: user} do
      a = note_fixture(user, title: "Alpha")
      b = note_fixture(user, title: "Beta")
      c = note_fixture(user, title: "Gamma")

      {:ok, view, _html} = live(conn, ~p"/notes/#{a.id}")
      view |> element("#pin-note") |> render_click()
      assert has_element?(view, "#pin-note.is-on")
      assert has_element?(view, "#notes-#{a.id} .note-row-pin.np-pin-solid")
      # A pushpin, not the map marker it used to be.
      assert has_element?(view, "#pin-note .np-pin-solid")
      refute has_element?(view, "[class*=hero-map-pin]")
      refute has_element?(view, "#notes-#{b.id} .note-row-pin")

      view |> element("#star-note") |> render_click()
      assert has_element?(view, "#star-note.is-on")
      assert has_element?(view, "#notes-#{a.id} .note-row-star")

      # The list is newest first (FR-09). The sort button puts pinned, then
      # starred notes first, and the choice lives in the URL. No Starred list
      # or filter any more.
      {:ok, view, _html} = live(conn, ~p"/notes/#{b.id}")
      view |> element("#star-note") |> render_click()
      {:ok, view, _html} = live(conn, ~p"/")
      refute has_element?(view, "#nav-starred")
      refute has_element?(view, "#filter-starred")

      assert row_ids(view) == ["notes-#{c.id}", "notes-#{b.id}", "notes-#{a.id}"]
      assert has_element?(view, "#sort-toggle[data-sort='newest']")

      view |> element("#sort-toggle") |> render_click()
      assert_patch(view, ~p"/?sort=pinned")
      assert has_element?(view, "#sort-toggle[data-sort='pinned']")
      assert row_ids(view) == ["notes-#{a.id}", "notes-#{b.id}", "notes-#{c.id}"]

      # Opening a note keeps the sort.
      assert has_element?(view, ~s|#notes-#{c.id}.note-row[href="/notes/#{c.id}?sort=pinned"]|)

      view |> element("#sort-toggle") |> render_click()
      assert_patch(view, ~p"/")
      assert row_ids(view) == ["notes-#{c.id}", "notes-#{b.id}", "notes-#{a.id}"]

      # Someone else (an Admin who can open the note) does not see these marks.
      admin = admin_fixture()
      {:ok, view, _html} = live(sign_in(build_conn(), admin), ~p"/notes/#{a.id}")
      refute has_element?(view, "#pin-note.is-on")
      refute has_element?(view, "#star-note.is-on")
    end

    test "a note opened by its address keeps its place in the list", %{conn: conn, user: user} do
      a = note_fixture(user, title: "Alpha")
      b = note_fixture(user, title: "Beta")
      c = note_fixture(user, title: "Gamma")
      newest_first = ["notes-#{c.id}", "notes-#{b.id}", "notes-#{a.id}"]

      for note <- [c, b, a] do
        {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")
        assert row_ids(view) == newest_first
        assert has_element?(view, "#notes-#{note.id}.note-row[aria-current]")
      end
    end

    test "shows who changed what and restores an earlier version", %{conn: conn, user: user} do
      note = note_fixture(user, title: "Rent", body: "first")
      {:ok, note} = Notes.update_note(user, note.id, %{"title" => "Rent paid"})

      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")
      view |> element("#panel-toggle") |> render_click()
      view |> element("#panel-tab-history") |> render_click()

      {:ok, versions} = Notes.list_versions(user, note.id)
      assert [latest, created] = versions

      assert has_element?(view, "#versions-#{latest.id}", user.username)
      assert has_element?(view, "#versions-#{created.id}", "Created the note")

      view |> element("#versions-#{created.id} button") |> render_click()
      assert has_element?(view, "#version-panel")
      assert has_element?(view, "#restore-version")

      view |> element("#restore-version") |> render_click()
      assert Repo.get!(Note, note.id).title == "Rent"
      assert has_element?(view, "textarea#note_title", ~r/^\s*Rent\s*$/)
      refute has_element?(view, "#version-panel")
    end
  end
end
