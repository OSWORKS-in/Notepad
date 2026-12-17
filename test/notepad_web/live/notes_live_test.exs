defmodule NotepadWeb.NotesLiveTest do
  use NotepadWeb.ConnCase

  import Phoenix.LiveViewTest
  alias Notepad.{Notes, Repo}
  alias Notepad.Notes.Note

  describe "signed out" do
    test "is sent to sign in", %{conn: conn} do
      user_fixture()
      assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/")
    end
  end

  describe "a User" do
    setup :signed_in_user

    test "sees their own notes and totals, not other people's (FR-07, FR-09)", %{
      conn: conn,
      user: user
    } do
      mine = note_fixture(user, title: "My note", amount: "0.10")
      note_fixture(user, title: "Second", amount: "0.20")
      theirs = note_fixture(user_fixture(), title: "Not mine")

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#notes-#{mine.id}", "My note")
      refute has_element?(view, "#notes-#{theirs.id}")
      assert has_element?(view, "#grand-total", "₹0.30")
      refute has_element?(view, "#page-total")
      assert has_element?(view, "#note-count", "2")
    end

    test "shows the empty state", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#notes-empty")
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
      for i <- 1..51, do: note_fixture(user, title: "n#{i}", amount: "1")

      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#page-total", "₹50.00")
      assert has_element?(view, "#grand-total", "₹51.00")

      view |> element("#next-page") |> render_click()
      assert_patch(view, ~p"/?page=2")
      assert has_element?(view, "#page-total", "₹1.00")
    end

    test "creates a note (FR-06)", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, ~p"/notes/new")

      view |> form("#note-form", note: %{title: "", amount: "1.234"}) |> render_change()
      assert has_element?(view, "#note-form", "please enter a title")

      view
      |> form("#note-form", note: %{title: "Milk", body: "2 litres", amount: "54.50"})
      |> render_submit()

      assert [%Note{id: id, title: "Milk", amount_paise: 5450, owner_id: owner}] = Repo.all(Note)
      assert owner == user.id

      # The note stays open beside the list, which now shows it.
      assert_patch(view, ~p"/notes/#{id}")
      assert render(view) =~ "Note saved."
      assert has_element?(view, "#notes-#{id}[aria-current=true]", "Milk")
      assert has_element?(view, "#note-form")
    end

    test "edits and deletes their note", %{conn: conn, user: user} do
      note = note_fixture(user, title: "Old")
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")

      view |> form("#note-form", note: %{title: "New"}) |> render_submit()
      assert Repo.get!(Note, note.id).title == "New"
      assert has_element?(view, "#notes-#{note.id}", "New")
      assert has_element?(view, "#save-state", "Saved")

      view |> element("#delete-note") |> render_click()
      assert has_element?(view, "#delete-dialog")
      view |> element("#confirm-delete") |> render_click()
      assert_patch(view, ~p"/")
      refute Repo.get(Note, note.id)
      refute has_element?(view, "#notes-#{note.id}")
      refute has_element?(view, "#note-form")
    end

    test "opens a note beside the list and keeps it open while searching", %{
      conn: conn,
      user: user
    } do
      a = note_fixture(user, title: "Rent", body: "December")
      b = note_fixture(user, title: "Groceries")

      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#editor-empty")
      refute has_element?(view, "#note-form")

      view |> element("#notes-#{a.id}") |> render_click()
      assert_patch(view, ~p"/notes/#{a.id}")
      assert has_element?(view, "#notes-#{a.id}[aria-current=true]")
      assert has_element?(view, "#notes-#{b.id}")
      assert has_element?(view, "#note_title[value=Rent]")

      view |> form("#note-form", note: %{title: "Rent (paid)"}) |> render_change()
      assert has_element?(view, "#save-state", "Unsaved changes")

      view |> element("#search-form") |> render_change(%{"q" => "groc"})
      assert_patch(view, ~p"/notes/#{a.id}?q=groc")
      refute has_element?(view, "#notes-#{a.id}")
      assert has_element?(view, "#note_title[value='Rent (paid)']")

      view |> element("#notes-#{b.id}") |> render_click()
      assert_patch(view, ~p"/notes/#{b.id}?q=groc")
      assert has_element?(view, "#note_title[value=Groceries]")
    end

    test "Close returns to the list", %{conn: conn, user: user} do
      note = note_fixture(user, title: "Rent")
      {:ok, view, _html} = live(conn, ~p"/notes/#{note.id}")

      view |> element("#close-editor") |> render_click()
      assert_patch(view, ~p"/")
      refute has_element?(view, "#note-form")
      refute has_element?(view, "#notes-#{note.id}[aria-current=true]")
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

      render_submit(view, "save", %{
        "note" => %{
          "id" => theirs.id,
          "owner_id" => other_user.id,
          "title" => "Changed",
          "body" => "",
          "amount" => ""
        }
      })

      assert Repo.get!(Note, theirs.id).title == "Not mine"
      assert %Note{title: "Changed", owner_id: owner_id} = Repo.get!(Note, mine.id)
      assert owner_id == user.id

      {:ok, view, _html} = live(conn, ~p"/notes/new")

      render_submit(view, "save", %{
        "note" => %{
          "owner_id" => other_user.id,
          "title" => "Planted",
          "body" => "",
          "amount" => ""
        }
      })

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
      view |> form("#export-form", export: %{folder: dir}) |> render_submit()

      assert render_async(view) =~ "Exported 1 note"
      assert [file] = File.ls!(dir)
      assert file =~ ~r/\.csv$/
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
      view |> form("#note-form", note: %{title: "Fixed"}) |> render_submit()

      assert {:ok, %{title: "Fixed"}} =
               Notes.get_note(Repo.get!(Notepad.Accounts.User, note.owner_id), note.id)
    end
  end
end
