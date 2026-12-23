defmodule Notepad.NotesOrderTest do
  # Each user's own order of the list, and duplicates.
  use Notepad.DataCase

  import Ecto.Query
  alias Notepad.{Notes, Repo}
  alias Notepad.Audit.Entry

  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAADUlEQVR4nGP4zwAE/wEHAAH/4iOeWQAAAABJRU5ErkJggg=="
       )

  defp titles(user, sort \\ "mine") do
    {:ok, page} = Notes.list_notes(user, %{"sort" => sort})
    Enum.map(page.entries, & &1.title)
  end

  # Newest first: D C B A.
  defp four_notes(user), do: Map.new(~w(A B C D), &{&1, note_fixture(user, title: &1).id})

  describe "move_note/4" do
    setup do
      user = user_fixture()
      %{user: user, ids: four_notes(user)}
    end

    test "puts a note above or below another, and says how many are above it",
         %{user: user, ids: ids} do
      refute Notes.own_order?(user)
      assert titles(user) == ~w(D C B A)

      # Up, to the very top.
      assert {:ok, 0} = Notes.move_note(user, ids["A"], {:above, ids["D"]}, "newest")
      assert Notes.own_order?(user)
      assert titles(user) == ~w(A D C B)

      # Down, to the very bottom.
      assert {:ok, 3} = Notes.move_note(user, ids["D"], {:below, ids["B"]}, "mine")
      assert titles(user) == ~w(A C B D)

      # One place down and one place up.
      assert {:ok, 1} = Notes.move_note(user, ids["A"], {:below, ids["C"]}, "mine")
      assert titles(user) == ~w(C A B D)
      assert {:ok, 2} = Notes.move_note(user, ids["D"], {:above, ids["B"]}, "mine")
      assert titles(user) == ~w(C A D B)

      # Beside itself: nothing moves.
      assert {:ok, 1} = Notes.move_note(user, ids["A"], {:above, ids["A"]}, "mine")
      assert titles(user) == ~w(C A D B)

      # The other orders are as they were.
      assert titles(user, "newest") == ~w(D C B A)
    end

    test "the first move starts from the order on screen; later ones keep the own order",
         %{user: user, ids: ids} do
      {:ok, true} = Notes.toggle_pin(user, ids["A"])
      assert titles(user, "pinned") == ~w(A D C B)

      {:ok, _} = Notes.move_note(user, ids["B"], {:above, ids["D"]}, "pinned")
      assert titles(user) == ~w(A B D C)

      # Dragged while the list shows newest first: only that note moves.
      {:ok, _} = Notes.move_note(user, ids["C"], {:above, ids["A"]}, "newest")
      assert titles(user) == ~w(C A B D)
      assert {:ok, %{pinned: true}} = Notes.get_note(user, ids["A"])
    end

    test "an edit moves nothing; a new note goes on top", %{user: user, ids: ids} do
      {:ok, _} = Notes.move_note(user, ids["A"], {:above, ids["C"]}, "newest")
      {:ok, _} = Notes.update_note(user, ids["B"], %{"body" => "edited"})
      assert titles(user) == ~w(D A C B)

      new = note_fixture(user, title: "New")
      assert titles(user) == ~w(New D A C B)

      {:ok, 4} = Notes.move_note(user, new.id, {:below, ids["B"]}, "mine")
      assert titles(user) == ~w(D A C B New)
    end

    test "deleting a note, moved or not, leaves the rest in order", %{user: user, ids: ids} do
      {:ok, _} = Notes.move_note(user, ids["A"], {:above, ids["C"]}, "newest")
      {:ok, _} = Notes.delete_note(user, ids["C"])
      assert titles(user) == ~w(D A B)
      assert {:ok, 2} = Notes.move_note(user, ids["D"], {:below, ids["B"]}, "mine")
      assert titles(user) == ~w(A B D)
    end

    test "is each user's own, and not logged", %{user: user, ids: ids} do
      admin = admin_fixture()
      entries = Repo.aggregate(Entry, :count)
      {:ok, _} = Notes.move_note(admin, ids["A"], {:above, ids["D"]}, "newest")
      assert titles(admin) == ~w(A D C B)
      assert titles(user) == ~w(D C B A)
      refute Notes.own_order?(user)
      assert Repo.aggregate(Entry, :count) == entries
    end

    test "refuses a note of someone else, on either side", %{user: user, ids: ids} do
      other = user_fixture()
      theirs = note_fixture(other, title: "Theirs")

      assert {:error, :forbidden} =
               Notes.move_note(user, theirs.id, {:above, ids["A"]}, "newest")

      assert {:error, :forbidden} =
               Notes.move_note(user, ids["A"], {:above, theirs.id}, "newest")

      assert {:error, :not_found} = Notes.move_note(user, ids["A"], {:above, "x"}, "newest")
      refute Notes.own_order?(user)
    end
  end

  describe "duplicate_note/2" do
    setup do
      %{user: user_fixture()}
    end

    test "copies the title, text, amount and pictures; the original stays as it was",
         %{user: user} do
      note = note_fixture(user, title: "Rent", amount: "1234.50")
      {:ok, asset} = Notes.add_asset(user, note.id, %{filename: "dot.png", data: @png})
      src = "/notes/#{note.id}/assets/#{asset.id}"

      content = %{
        "type" => "doc",
        "content" => [
          %{"type" => "paragraph", "content" => [%{"type" => "text", "text" => "December"}]},
          %{"type" => "image", "attrs" => %{"src" => src, "alt" => "dot"}}
        ]
      }

      {:ok, _} = Notes.autosave(user, note.id, %{"content" => content}, note.lock_version)
      {:ok, before} = Notes.get_note(user, note.id)

      assert {:ok, created} = Notes.duplicate_note(user, note.id)
      {:ok, copy} = Notes.get_note(user, created.id)

      assert copy.id != note.id
      assert %{title: "Rent", amount_paise: 123_450} = copy
      assert copy.owner_id == user.id and copy.duplicate_of_id == note.id
      assert copy.duplicate_of_title == "Rent"
      assert copy.body == before.body

      # The picture belongs to the new note and has the same bytes.
      assert [paragraph, %{"type" => "image", "attrs" => %{"src" => new_src}}] =
               copy.content["content"]

      assert paragraph == hd(before.content["content"])
      ["", "notes", owner_id, "assets", new_asset] = String.split(new_src, "/")
      assert owner_id == to_string(copy.id) and new_asset != to_string(asset.id)
      assert {:ok, %{data: @png}} = Notes.get_asset(user, copy.id, new_asset)

      {:ok, original} = Notes.get_note(user, note.id)

      assert Map.take(original, [:title, :body, :content, :lock_version, :updated_at]) ==
               Map.take(before, [:title, :body, :content, :lock_version, :updated_at])

      # The copy outlives the original, picture and all.
      {:ok, _} = Notes.delete_note(user, note.id)
      assert {:ok, %{data: @png}} = Notes.get_asset(user, copy.id, new_asset)

      assert {:ok, %{duplicate_of_id: id, duplicate_of_title: nil}} =
               Notes.get_note(user, copy.id)

      assert id == note.id
    end

    test "works for a plain note and is logged once", %{user: user} do
      note = note_fixture(user, title: "Plain", body: "just text")
      assert {:ok, copy} = Notes.duplicate_note(user, note.id)
      assert {:ok, %{title: "Plain", body: "just text"}} = Notes.get_note(user, copy.id)

      assert [entry] = Repo.all(from e in Entry, where: e.action == "note_duplicate")
      assert entry.note_id == copy.id and entry.details["duplicate_of"] == note.id

      refute Repo.exists?(
               from e in Entry, where: e.action == "note_create" and e.note_id == ^copy.id
             )
    end

    test "an Admin's duplicate is the Admin's; a User cannot duplicate another's note",
         %{user: user} do
      note = note_fixture(user, title: "Uma's")
      admin = admin_fixture()
      assert {:ok, copy} = Notes.duplicate_note(admin, note.id)
      assert copy.owner_id == admin.id

      count = Repo.aggregate(Notepad.Notes.Note, :count)
      assert {:error, :forbidden} = Notes.duplicate_note(user_fixture(), note.id)
      assert {:error, :not_found} = Notes.duplicate_note(user, 999_999_999)
      assert Repo.aggregate(Notepad.Notes.Note, :count) == count

      # The title of a note the reader may not see is not given away.
      {:ok, _} = Notes.duplicate_note(user, note.id)
      hidden = Repo.update!(Ecto.Changeset.change(copy, owner_id: user_fixture().id))
      reader = Repo.get!(Notepad.Accounts.User, hidden.owner_id)
      assert {:ok, %{duplicate_of_title: nil}} = Notes.get_note(reader, hidden.id)
    end
  end
end
