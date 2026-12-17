defmodule Notepad.NotesAutosaveTest do
  use Notepad.DataCase

  import Ecto.Query
  alias Notepad.{Notes, Repo}
  alias Notepad.Audit.Entry
  alias Notepad.Notes.{Note, Version}

  setup do
    anu = user_fixture(username: "anu")

    %{
      admin: admin_fixture(),
      anu: anu,
      babu: user_fixture(username: "babu"),
      note: note_fixture(anu, title: "Rent", body: "first", amount: "10.00")
    }
  end

  defp updates(note_id) do
    Repo.all(
      from e in Entry,
        where: e.action == "note_update" and e.note_id == ^note_id,
        order_by: e.id
    )
  end

  defp open_sessions(note_id),
    do: Repo.all(from v in Version, where: v.note_id == ^note_id and is_nil(v.closed_at))

  describe "autosave/4 and edit sessions (FR-06, FR-12)" do
    test "saves at once but logs one entry, with start and end values, when the session closes",
         %{anu: anu, note: note} do
      assert {:ok, n1} = Notes.autosave(anu, note.id, %{"body" => "second"}, note.lock_version)
      assert n1.body == "second"
      assert n1.updated_by_id == anu.id

      assert {:ok, n2} =
               Notes.autosave(
                 anu,
                 note.id,
                 %{"body" => "third", "title" => "Rent Dec"},
                 n1.lock_version
               )

      assert n2.lock_version == note.lock_version + 2
      assert updates(note.id) == []
      assert [%Version{base: %{"body" => "first"}, body: "third"}] = open_sessions(note.id)

      :ok = Notes.close_edits(note.id, anu.id)

      assert [%Entry{user_id: user_id, details: details}] = updates(note.id)
      assert user_id == anu.id
      assert details["body"] == %{"old" => "first", "new" => "third"}
      assert details["title"] == %{"old" => "Rent", "new" => "Rent Dec"}
      assert %{"from" => _, "to" => _} = details["session"]
      refute Map.has_key?(details, "amount_paise")
      assert open_sessions(note.id) == []

      # Closing again writes nothing more.
      :ok = Notes.close_edits(note.id, anu.id)
      assert length(updates(note.id)) == 1
    end

    test "nothing is logged or kept when the text is put back as it was",
         %{anu: anu, note: note} do
      {:ok, n1} = Notes.autosave(anu, note.id, %{"body" => "oops"}, note.lock_version)
      {:ok, _} = Notes.autosave(anu, note.id, %{"body" => "first"}, n1.lock_version)
      :ok = Notes.close_edits(note.id, anu.id)

      assert updates(note.id) == []

      assert [%Version{kind: "create"}] =
               Repo.all(from v in Version, where: v.note_id == ^note.id)
    end

    test "a change to formatting only is logged as such", %{anu: anu, note: note} do
      bold = %{
        "type" => "doc",
        "content" => [
          %{
            "type" => "paragraph",
            "content" => [
              %{"type" => "text", "text" => "first", "marks" => [%{"type" => "bold"}]}
            ]
          }
        ]
      }

      {:ok, n1} = Notes.autosave(anu, note.id, %{"content" => bold}, note.lock_version)
      assert n1.body == "first"
      :ok = Notes.close_edits(note.id, anu.id)

      assert [%Entry{details: %{"format_only" => true} = details}] = updates(note.id)
      refute Map.has_key?(details, "body")
    end

    test "idle sessions are closed by the sweep, e.g. after a crash", %{anu: anu, note: note} do
      {:ok, _} = Notes.autosave(anu, note.id, %{"body" => "typed"}, note.lock_version)

      assert Notes.close_idle_edits(DateTime.utc_now()) == 0
      assert updates(note.id) == []

      later = DateTime.add(DateTime.utc_now(), 121, :second)
      assert Notes.close_idle_edits(later) == 1
      assert [%Entry{details: %{"body" => %{"new" => "typed"}}}] = updates(note.id)
    end

    test "a stale editor gets a conflict naming who saved, and saves nothing",
         %{admin: admin, anu: anu, note: note} do
      {:ok, _} = Notes.autosave(admin, note.id, %{"body" => "admin's"}, note.lock_version)

      assert {:error, {:conflict, name}} =
               Notes.autosave(anu, note.id, %{"body" => "mine"}, note.lock_version)

      assert name == admin.username
      assert Repo.get!(Note, note.id).body == "admin's"
    end

    test "invalid input is refused with the changeset", %{anu: anu, note: note} do
      assert {:error, %Ecto.Changeset{}} =
               Notes.autosave(anu, note.id, %{"title" => ""}, note.lock_version)
    end

    test "a User cannot autosave someone else's note", %{babu: babu, note: note} do
      assert {:error, :forbidden} =
               Notes.autosave(babu, note.id, %{"body" => "x"}, note.lock_version)

      assert Repo.get!(Note, note.id).body == "first"
    end

    test "deleting a note closes its open sessions first", %{anu: anu, note: note} do
      {:ok, _} = Notes.autosave(anu, note.id, %{"body" => "last words"}, note.lock_version)
      {:ok, _} = Notes.delete_note(anu, note.id)

      actions =
        Repo.all(from e in Entry, where: e.note_id == ^note.id, order_by: e.id, select: e.action)

      assert actions == ["note_create", "note_update", "note_delete"]
    end
  end

  describe "version history and restore" do
    test "lists versions newest first and restores one as a logged change",
         %{anu: anu, babu: babu, note: note} do
      {:ok, n1} = Notes.autosave(anu, note.id, %{"body" => "second"}, note.lock_version)
      :ok = Notes.close_edits(note.id, anu.id)
      {:ok, _} = Notes.update_note(anu, n1.id, %{"body" => "third"})

      assert {:ok, [v3, v2, v1]} = Notes.list_versions(anu, note.id)
      assert {v1.kind, v1.body} == {"create", "first"}
      assert {v2.kind, v2.body} == {"edit", "second"}
      assert v3.body == "third"
      assert v2.username == "anu"

      assert {:error, :forbidden} = Notes.list_versions(babu, note.id)
      assert {:error, :forbidden} = Notes.restore_version(babu, v1.id)

      assert {:ok, restored} = Notes.restore_version(anu, v1.id)
      assert restored.body == "first"

      assert %Entry{details: %{"restored_from" => %{"version_id" => id}}} =
               List.last(updates(note.id))

      assert id == v1.id
      assert {:ok, [%Version{kind: "restore"} | _]} = Notes.list_versions(anu, note.id)
    end
  end

  describe "pins and stars" do
    test "are personal, and pinned then starred notes come first",
         %{admin: admin, anu: anu, note: note} do
      starred = note_fixture(anu, title: "Starred")
      note_fixture(anu, title: "Newest")

      assert {:ok, %{entries: [%{title: "Newest"}, %{title: "Starred"}, %{title: "Rent"}]}} =
               Notes.list_notes(anu)

      assert {:ok, true} = Notes.toggle_pin(anu, note.id)
      assert {:ok, true} = Notes.toggle_star(anu, starred.id)

      assert {:ok,
              %{
                entries: [
                  %{title: "Rent", pinned: true},
                  %{title: "Starred", starred: true},
                  %{title: "Newest", pinned: false, starred: false}
                ]
              }} = Notes.list_notes(anu)

      # The Admin sees the same notes, but not anu's pin or star.
      assert {:ok, %{entries: entries}} = Notes.list_notes(admin)
      refute Enum.any?(entries, &(&1.pinned or &1.starred))
      assert {:ok, %{pinned: false}} = Notes.get_note(admin, note.id)
      assert {:ok, %{pinned: true}} = Notes.get_note(anu, note.id)

      assert {:ok, false} = Notes.toggle_pin(anu, note.id)
      assert {:ok, %{pinned: false}} = Notes.get_note(anu, note.id)
    end

    test "only on notes the user may open", %{babu: babu, note: note} do
      assert {:error, :forbidden} = Notes.toggle_star(babu, note.id)
    end
  end

  describe "images" do
    @png <<0x89, "PNG\r\n", 0x1A, "\n", 0::size(64)>>

    test "accepts real images up to 5 MB, by their bytes, not their name",
         %{anu: anu, babu: babu, admin: admin, note: note} do
      assert {:ok, asset} = Notes.add_asset(anu, note.id, %{filename: "../a.png", data: @png})
      assert asset.content_type == "image/png"
      assert asset.filename == "a.png"

      assert {:error, _} =
               Notes.add_asset(anu, note.id, %{filename: "x.png", data: "<svg onload=x>"})

      big = <<0xFF, 0xD8, 0xFF>> <> :binary.copy(<<0>>, Notes.asset_max_bytes())

      assert {:error, "Images can be at most 5 MB."} =
               Notes.add_asset(anu, note.id, %{filename: "big.jpg", data: big})

      assert {:error, :forbidden} =
               Notes.add_asset(babu, note.id, %{filename: "a.png", data: @png})

      assert {:ok, [listed]} = Notes.list_assets(anu, note.id)
      assert listed.data == nil
      assert {:ok, %{data: @png}} = Notes.get_asset(admin, note.id, asset.id)
      assert {:error, :forbidden} = Notes.get_asset(babu, note.id, asset.id)
      assert {:error, :not_found} = Notes.get_asset(anu, note.id + 1000, asset.id)
    end
  end
end
