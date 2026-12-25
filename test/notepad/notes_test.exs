defmodule Notepad.NotesTest do
  use Notepad.DataCase

  import Ecto.Query
  alias Notepad.{Notes, Repo}
  alias Notepad.Audit.Entry
  alias Notepad.Notes.Note

  setup do
    %{
      admin: admin_fixture(),
      anu: user_fixture(username: "anu"),
      babu: user_fixture(username: "babu")
    }
  end

  describe "permissions enforced in the backend (FR-07, FR-08, AT-04)" do
    test "a User sees only their own notes; an Admin sees all", %{
      admin: admin,
      anu: anu,
      babu: babu
    } do
      note_fixture(anu, title: "anu's")
      note_fixture(babu, title: "babu's")

      assert {:ok, %{entries: [%{title: "anu's"}], total_count: 1}} = Notes.list_notes(anu)
      assert {:ok, %{total_count: 2}} = Notes.list_notes(admin)
    end

    test "a forged id for someone else's note is refused, changes nothing, and is logged",
         %{anu: anu, babu: babu} do
      note = note_fixture(babu, title: "private", amount: "10.00")

      assert {:error, :forbidden} = Notes.get_note(anu, note.id)
      assert {:error, :forbidden} = Notes.update_note(anu, note.id, %{"title" => "hacked"})
      assert {:error, :forbidden} = Notes.delete_note(anu, note.id)

      assert %Note{title: "private", amount_paise: 1000} = Repo.get!(Note, note.id)

      denied =
        Repo.all(from e in Entry, where: e.action == "access_denied" and e.user_id == ^anu.id)

      assert length(denied) == 3
      assert Enum.all?(denied, &(&1.note_id == note.id))
    end

    test "the owner cannot be changed through the form", %{anu: anu, babu: babu} do
      {:ok, note} = Notes.create_note(anu, %{"title" => "x", "owner_id" => babu.id})
      assert note.owner_id == anu.id

      {:ok, note} = Notes.update_note(anu, note.id, %{"title" => "y", "owner_id" => babu.id})
      assert note.owner_id == anu.id
    end

    test "an Admin can edit and delete anyone's note", %{admin: admin, anu: anu} do
      note = note_fixture(anu)

      assert {:ok, %Note{title: "fixed"}} =
               Notes.update_note(admin, note.id, %{"title" => "fixed"})

      assert {:ok, _} = Notes.delete_note(admin, note.id)
      refute Repo.get(Note, note.id)
    end

    test "a deactivated user is refused everything", %{admin: admin, anu: anu} do
      note = note_fixture(anu)
      {:ok, anu} = Notepad.Accounts.set_active(admin, anu.id, false)
      assert {:error, :forbidden} = Notes.list_notes(anu)
      assert {:error, :forbidden} = Notes.update_note(anu, note.id, %{"title" => "x"})
    end

    test "unknown or junk ids are not found", %{anu: anu} do
      assert {:error, :not_found} = Notes.get_note(anu, 999_999)
      assert {:error, :not_found} = Notes.get_note(anu, "1; DROP TABLE notes")
    end
  end

  describe "validation (FR-06)" do
    test "title is required and at most 200 characters", %{anu: anu} do
      assert {:error, cs} = Notes.create_note(anu, %{"title" => "  "})
      assert errors_on(cs).title != []

      assert {:error, cs} = Notes.create_note(anu, %{"title" => String.duplicate("é", 201)})
      assert errors_on(cs).title != []

      assert {:ok, _} = Notes.create_note(anu, %{"title" => String.duplicate("é", 200)})
    end

    test "body is at most 100,000 characters", %{anu: anu} do
      assert {:error, cs} =
               Notes.create_note(anu, %{"title" => "t", "body" => String.duplicate("a", 100_001)})

      assert errors_on(cs).body != []

      assert {:ok, _} =
               Notes.create_note(anu, %{"title" => "t", "body" => String.duplicate("அ", 100_000)})
    end

    test "a bad amount is refused with a message", %{anu: anu} do
      assert {:error, cs} = Notes.create_note(anu, %{"title" => "t", "amount" => "1.234"})
      assert errors_on(cs).amount != []
    end
  end

  describe "amounts (FR-11)" do
    test "are stored as integer paise and totals are exact", %{anu: anu} do
      note_fixture(anu, amount: "0.10")
      note_fixture(anu, amount: "0.20")
      note_fixture(anu, amount: "")

      assert {:ok, %{total_paise: 30, page_total_paise: 30}} = Notes.list_notes(anu)

      assert Repo.all(from n in Note, where: not is_nil(n.amount_paise), select: n.amount_paise)
             |> Enum.sort() == [10, 20]
    end

    test "the page total and the grand total differ when there are several pages", %{anu: anu} do
      for i <- 1..3, do: note_fixture(anu, title: "n#{i}", amount: "1.00")

      assert {:ok, %{total_paise: 300, page_total_paise: 200, total_pages: 2}} =
               Notes.list_notes(anu, %{}, per_page: 2)
    end
  end

  describe "list, paging and search (FR-09, FR-10)" do
    test "newest first, paged", %{anu: anu} do
      for i <- 1..5, do: note_fixture(anu, title: "n#{i}")

      {:ok, page1} = Notes.list_notes(anu, %{}, per_page: 2)
      assert Enum.map(page1.entries, & &1.title) == ["n5", "n4"]
      assert page1.total_count == 5 and page1.total_pages == 3

      {:ok, page3} = Notes.list_notes(anu, %{"page" => "3"}, per_page: 2)
      assert Enum.map(page3.entries, & &1.title) == ["n1"]

      {:ok, beyond} = Notes.list_notes(anu, %{"page" => "99"}, per_page: 2)
      assert beyond.page == 3
    end

    test "an edit moves a note to the top", %{anu: anu} do
      old = note_fixture(anu, title: "old")
      note_fixture(anu, title: "new")
      {:ok, _} = Notes.update_note(anu, old.id, %{"body" => "changed"})
      assert {:ok, %{entries: [%{title: "old"} | _]}} = Notes.list_notes(anu)
    end

    test "searches title and body, ignoring case", %{anu: anu, babu: babu} do
      note_fixture(anu, title: "Grocery list", body: "rice")
      note_fixture(anu, title: "Rent", body: "Paid to the LANDLORD")
      note_fixture(babu, title: "landlord's number")

      assert {:ok, %{entries: [%{title: "Grocery list"}]}} =
               Notes.list_notes(anu, %{"q" => "GROCERY"})

      assert {:ok, %{entries: [%{title: "Rent"}]}} = Notes.list_notes(anu, %{"q" => "landlord"})
    end

    test "ignores case in every language, and how a letter was typed", %{anu: anu} do
      note_fixture(anu, title: "ÄRZTE Rechnung", body: "Чек ОПЛАЧЕН")
      note_fixture(anu, title: "Café", body: "ரொக்கம்")

      for {typed, title} <- [
            {"ärzte", "ÄRZTE Rechnung"},
            {"оплачен", "ÄRZTE Rechnung"},
            # é as e + accent, and the Tamil vowel ொ as its two halves.
            {"cafe\u0301", "Café"},
            {"ர\u0BC6\u0BBE", "Café"}
          ] do
        assert {:ok, %{entries: [%Note{title: ^title}]}} = Notes.list_notes(anu, %{"q" => typed})
      end
    end

    test "finds the new text after an edit, not the old one", %{anu: anu} do
      note = note_fixture(anu, title: "Rent", body: "January")
      {:ok, _} = Notes.autosave(anu, note.id, %{"body" => "FEBRUARY"}, note.lock_version)

      assert {:ok, %{total_count: 0}} = Notes.list_notes(anu, %{"q" => "january"})
      assert {:ok, %{total_count: 1}} = Notes.list_notes(anu, %{"q" => "february"})
      assert {:ok, %{total_count: 1}} = Notes.list_notes(anu, %{"q" => "rent"})
    end

    test "% and _ in the search are matched literally", %{anu: anu} do
      note_fixture(anu, title: "50% off")
      note_fixture(anu, title: "500 off")
      note_fixture(anu, title: "a_b")
      note_fixture(anu, title: "axb")

      assert {:ok, %{entries: [%{title: "50% off"}]}} = Notes.list_notes(anu, %{"q" => "50%"})
      assert {:ok, %{entries: [%{title: "a_b"}]}} = Notes.list_notes(anu, %{"q" => "a_b"})
    end
  end

  describe "activity log (FR-12, FR-13)" do
    test "create, update and delete are logged with old and new values", %{anu: anu} do
      {:ok, note} = Notes.create_note(anu, %{"title" => "Milk", "amount" => "40"})
      {:ok, _} = Notes.update_note(anu, note.id, %{"title" => "Milk", "amount" => "45.50"})
      {:ok, _} = Notes.delete_note(anu, note.id)

      [create, update, delete] =
        Repo.all(from e in Entry, where: e.note_id == ^note.id, order_by: e.id)

      assert create.action == "note_create"
      assert create.details["new"]["amount_paise"] == 4000

      assert update.action == "note_update"
      assert update.details["amount_paise"] == %{"old" => 4000, "new" => 4550}
      refute Map.has_key?(update.details, "title")
      assert update.username == "anu"

      assert delete.action == "note_delete"
      assert delete.details["old"]["title"] == "Milk"
    end

    test "saving without changes writes no log entry", %{anu: anu} do
      note = note_fixture(anu, title: "same")
      count = Repo.aggregate(Entry, :count)
      {:ok, _} = Notes.update_note(anu, note.id, %{"title" => "same", "body" => note.body})
      assert Repo.aggregate(Entry, :count) == count
    end

    test "a failed save writes neither the note nor the log entry", %{anu: anu} do
      count = Repo.aggregate(Entry, :count)
      assert {:error, _} = Notes.create_note(anu, %{"title" => ""})
      assert Repo.aggregate(Entry, :count) == count
      assert Repo.aggregate(Note, :count) == 0
    end

    test "the log is admin-only and filterable", %{admin: admin, anu: anu, babu: babu} do
      note_fixture(anu)
      note_fixture(babu)

      assert {:error, :forbidden} = Notepad.Audit.list(anu, %{})

      {:ok, page} =
        Notepad.Audit.list(admin, %{"user_id" => to_string(anu.id), "action" => "note_create"})

      assert [%{username: "anu"}] = page.entries

      today = Date.to_iso8601(Notepad.LocalTime.today())

      {:ok, page} =
        Notepad.Audit.list(admin, %{"from" => today, "to" => today, "action" => "note_create"})

      assert page.total_count == 2

      tomorrow = Notepad.LocalTime.today() |> Date.add(1) |> Date.to_iso8601()
      {:ok, page} = Notepad.Audit.list(admin, %{"from" => tomorrow})
      assert page.total_count == 0
    end
  end
end
