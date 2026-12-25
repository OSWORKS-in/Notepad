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
    test "logs each save with its old and new values as it is saved (FR-12)",
         %{anu: anu, note: note} do
      assert {:ok, n1} = Notes.autosave(anu, note.id, %{"body" => "second"}, note.lock_version)
      assert n1.body == "second"
      assert n1.updated_by_id == anu.id

      assert [%Version{id: session_id}] = open_sessions(note.id)

      assert [%Entry{user_id: user_id, session_id: ^session_id, details: first}] =
               updates(note.id)

      assert user_id == anu.id
      assert first["body"] == %{"old" => "first", "new" => "second"}
      refute Map.has_key?(first, "title")

      assert {:ok, n2} =
               Notes.autosave(
                 anu,
                 note.id,
                 %{"body" => "third", "title" => "Rent Dec"},
                 n1.lock_version
               )

      assert n2.lock_version == note.lock_version + 2
      assert [%Version{base: %{"body" => "first"}, body: "third"}] = open_sessions(note.id)

      assert [_, %Entry{session_id: ^session_id, details: second}] = updates(note.id)
      assert second["body"] == %{"old" => "second", "new" => "third"}
      assert second["title"] == %{"old" => "Rent", "new" => "Rent Dec"}
      assert second["title_now"] == "Rent Dec"
      refute Map.has_key?(second, "amount_paise")

      # Closing the session ends it in the history and logs nothing more.
      :ok = Notes.close_edits(note.id, anu.id)
      assert open_sessions(note.id) == []
      assert length(updates(note.id)) == 2
      :ok = Notes.close_edits(note.id, anu.id)
      assert length(updates(note.id)) == 2
    end

    test "a refused save writes neither the note nor a log entry", %{
      admin: admin,
      anu: anu,
      note: note
    } do
      {:ok, _} = Notes.autosave(admin, note.id, %{"body" => "admin's"}, note.lock_version)

      assert {:error, {:conflict, _}} =
               Notes.autosave(anu, note.id, %{"body" => "mine"}, note.lock_version)

      assert {:error, %Ecto.Changeset{}} =
               Notes.autosave(anu, note.id, %{"title" => ""}, nil)

      assert [%Entry{user_id: user_id}] = updates(note.id)
      assert user_id == admin.id
    end

    test "text put back as it was keeps its saves in the log but no version",
         %{anu: anu, note: note} do
      {:ok, n1} = Notes.autosave(anu, note.id, %{"body" => "oops"}, note.lock_version)
      {:ok, _} = Notes.autosave(anu, note.id, %{"body" => "first"}, n1.lock_version)
      :ok = Notes.close_edits(note.id, anu.id)

      assert [%Entry{details: %{"body" => %{"new" => "oops"}}}, %Entry{}] = updates(note.id)

      assert [%Version{kind: "create"}] =
               Repo.all(from v in Version, where: v.note_id == ^note.id)
    end

    test "the activity log counts a session's saves as one row, on one page",
         %{admin: admin, anu: anu, note: note} do
      {:ok, n1} = Notes.autosave(anu, note.id, %{"body" => "a"}, note.lock_version)
      {:ok, n2} = Notes.autosave(anu, note.id, %{"body" => "ab"}, n1.lock_version)
      {:ok, _} = Notes.autosave(anu, note.id, %{"body" => "abc"}, n2.lock_version)
      other = note_fixture(anu, title: "Other")

      filters = %{"user_id" => to_string(anu.id)}

      # Rows, newest first: Other's creation, the session, Rent's creation.
      assert {:ok, %{total_count: 3, total_pages: 2, entries: entries}} =
               Notepad.Audit.list(admin, filters, per_page: 2)

      assert Enum.map(entries, & &1.action) ==
               ["note_create", "note_update", "note_update", "note_update"]

      assert hd(entries).note_id == other.id

      assert {:ok, %{entries: [%Entry{action: "note_create", note_id: note_id}]}} =
               Notepad.Audit.list(admin, Map.put(filters, "page", "2"), per_page: 2)

      assert note_id == note.id
    end

    test "a session opened by an older version of the app is logged when it closes",
         %{anu: anu, note: note} do
      # 0.2.0 kept the saves in the open version and logged only at the end.
      Repo.update_all(from(n in Note, where: n.id == ^note.id), set: [body: "typed"])

      Repo.insert!(%Version{
        note_id: note.id,
        user_id: anu.id,
        username: anu.username,
        base: %{"title" => "Rent", "body" => "first", "amount_paise" => 1000},
        title: "Rent",
        body: "typed",
        amount_paise: 1000,
        kind: "edit"
      })

      :ok = Notes.close_edits(note.id, anu.id)

      assert [%Entry{session_id: nil, details: details}] = updates(note.id)
      assert details["body"] == %{"old" => "first", "new" => "typed"}
      assert %{"from" => _, "to" => _} = details["session"]
    end

    test "of a long text only the changed part is logged", %{anu: anu, note: note} do
      long = String.duplicate("one line of a long note\n", 400)
      {:ok, n1} = Notes.autosave(anu, note.id, %{"body" => long}, note.lock_version)
      {:ok, _} = Notes.autosave(anu, note.id, %{"body" => long <> "end"}, n1.lock_version)

      assert [%Entry{details: details} | _] = Enum.sort_by(updates(note.id), &(-&1.id))
      assert details["body"] == %{"at" => String.length(long), "old" => "", "new" => "end"}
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

      assert [%Entry{details: %{"format_only" => true} = details}] = updates(note.id)
      refute Map.has_key?(details, "body")
    end

    test "idle sessions are closed by the sweep, e.g. after a crash", %{anu: anu, note: note} do
      {:ok, _} = Notes.autosave(anu, note.id, %{"body" => "typed"}, note.lock_version)
      assert [%Entry{details: %{"body" => %{"new" => "typed"}}}] = updates(note.id)

      assert Notes.close_idle_edits(DateTime.utc_now()) == 0
      assert [_] = open_sessions(note.id)

      later = DateTime.add(DateTime.utc_now(), 121, :second)
      assert Notes.close_idle_edits(later) == 1
      assert open_sessions(note.id) == []
      assert [_] = updates(note.id)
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
    test "are personal; the list stays newest first unless asked for pinned first (FR-09)",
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
                  %{title: "Newest", pinned: false, starred: false},
                  %{title: "Starred", starred: true},
                  %{title: "Rent", pinned: true}
                ]
              }} = Notes.list_notes(anu)

      assert {:ok,
              %{
                entries: [
                  %{title: "Rent", pinned: true},
                  %{title: "Starred", starred: true},
                  %{title: "Newest", pinned: false, starred: false}
                ]
              }} = Notes.list_notes(anu, %{"sort" => "pinned"})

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
