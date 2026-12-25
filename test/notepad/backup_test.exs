defmodule Notepad.BackupTest do
  # Not async: restore replaces whole tables and the pre-restore folder is shared.
  use Notepad.DataCase, async: false
  @moduletag :capture_log

  import Ecto.Query
  alias Notepad.{Backup, Export, Notes, Registration, RegistrationStub, Repo, Setting}
  alias Notepad.Audit.Entry
  alias Notepad.Backup.Daily
  alias Notepad.Notes.Note

  setup do
    File.rm_rf!(Backup.pre_restore_dir())
    File.rm_rf!(Backup.auto_dir())
    admin = admin_fixture(username: "admin")
    user = user_fixture(username: "uma")
    %{admin: admin, user: user, dir: tmp_folder("backup")}
  end

  describe "backup (FR-15)" do
    test "writes one dated file holding all data", %{admin: admin, user: user, dir: dir} do
      note_fixture(user, title: "keep me", amount: "12.34")

      assert {:ok, %{path: path, counts: counts}} = Backup.create(admin, dir)
      assert Path.dirname(path) == dir
      assert Path.basename(path) =~ ~r/^notepad-backup-\d{4}-\d{2}-\d{2}_\d{6}\.npbak$/
      assert counts["users"] == 2 and counts["notes"] == 1
      assert File.ls!(dir) == [Path.basename(path)], "no .part file is left behind"

      assert {:ok, info} = Backup.inspect_file(path)
      assert info.counts == counts
      assert Repo.exists?(from e in Entry, where: e.action == "backup")
    end

    test "two backups in the same second get different names", %{admin: admin, dir: dir} do
      {:ok, %{path: a}} = Backup.create(admin, dir)
      {:ok, %{path: b}} = Backup.create(admin, dir)
      assert a != b
    end

    test "only Admins can back up or restore", %{user: user, dir: dir} do
      assert {:error, :forbidden} = Backup.create(user, dir)
      assert {:error, :forbidden} = Backup.restore(user, Path.join(dir, "x.npbak"))
    end

    test "a missing folder gives a plain message", %{admin: admin, dir: dir} do
      assert {:error, message} = Backup.create(admin, Path.join(dir, "not-there"))
      assert message =~ "does not exist"
    end
  end

  describe "restore (FR-17)" do
    test "puts data back to the backup and keeps a pre-restore copy", %{
      admin: admin,
      user: user,
      dir: dir
    } do
      kept = note_fixture(user, title: "before", amount: "0.10")
      {:ok, %{path: path}} = Backup.create(admin, dir)

      {:ok, _} = Notes.update_note(user, kept.id, %{"title" => "after"})
      later = note_fixture(user, title: "added later")

      assert {:ok, %{pre_restore_path: pre, counts: %{"notes" => 1}}} =
               Backup.restore(admin, path)

      assert %Note{title: "before", amount_paise: 10} = Repo.get!(Note, kept.id)
      refute Repo.get(Note, later.id)
      assert File.exists?(pre)
      assert Path.dirname(pre) == Backup.pre_restore_dir()

      # The pre-restore copy holds the data as it was just before the restore.
      assert {:ok, %{counts: %{"notes" => 2}}} = Backup.inspect_file(pre)

      # New rows after a restore do not collide with restored ids.
      assert %Note{} = note_fixture(user, title: "after restore")
    end

    test "restores more rows than one insert batch, owners before their notes", %{
      admin: admin,
      dir: dir
    } do
      # Several batches of notes and log rows (rows are written 200 at a time),
      # so notes are written while users were still held back before the fix.
      {:ok, 650} = Notepad.LoadTest.seed(650)
      for i <- 1..230, do: Notepad.Audit.log(admin, "sign_in", details: %{"n" => i})
      users = Repo.aggregate(Notepad.Accounts.User, :count)
      {:ok, %{path: path}} = Backup.create(admin, dir)

      Repo.delete_all(Note)

      assert {:ok, %{counts: counts}} = Backup.restore(admin, path)
      assert counts["notes"] == 650 and counts["activity_log"] >= 230
      assert Repo.aggregate(Note, :count) == 650
      assert Repo.aggregate(Notepad.Accounts.User, :count) == users
      # The restored log plus the restore's own entry.
      assert Repo.aggregate(Entry, :count) == counts["activity_log"] + 1
    end

    test "signs everyone out", %{admin: admin, user: user, dir: dir} do
      token = Notepad.Accounts.create_session(user)
      {:ok, %{path: path}} = Backup.create(admin, dir)
      {:ok, _} = Backup.restore(admin, path)
      assert {:error, :invalid} = Notepad.Accounts.session_user(token)
    end

    test "the restore itself is logged after the restored log", %{admin: admin, dir: dir} do
      {:ok, %{path: path}} = Backup.create(admin, dir)
      {:ok, _} = Backup.restore(admin, path)
      last = Repo.one(from e in Entry, order_by: [desc: e.id], limit: 1)
      assert last.action == "restore"
    end

    test "a file that is not a backup is refused", %{admin: admin, dir: dir} do
      path = Path.join(dir, "holiday.npbak")
      File.write!(path, "just some text")
      assert {:error, "This file is not an OSNotepad backup."} = Backup.inspect_file(path)
      assert {:error, _} = Backup.restore(admin, path)
    end

    test "a damaged backup is refused and nothing changes", %{admin: admin, user: user, dir: dir} do
      note_fixture(user, title: "original")
      {:ok, %{path: path}} = Backup.create(admin, dir)
      note_fixture(user, title: "current")

      # Change one row but keep valid gzip, so only the checksum can catch it.
      text = path |> File.read!() |> :zlib.gunzip()
      tampered = String.replace(text, "original", "tampered")
      bad = Path.join(dir, "tampered.npbak")
      File.write!(bad, :zlib.gzip(tampered))

      assert {:error, message} = Backup.restore(admin, bad)
      assert message =~ ~r/damaged|checksum/i
      assert Repo.aggregate(Note, :count) == 2
      assert Backup.list_backups(Backup.pre_restore_dir()) == []
    end

    test "a cut-off backup is refused", %{admin: admin, user: user, dir: dir} do
      for i <- 1..20, do: note_fixture(user, title: "n#{i}", body: String.duplicate("x", 500))
      {:ok, %{path: path}} = Backup.create(admin, dir)
      text = path |> File.read!() |> :zlib.gunzip()
      cut = Path.join(dir, "cut.npbak")
      File.write!(cut, :zlib.gzip(binary_part(text, 0, div(byte_size(text), 2))))

      assert {:error, _} = Backup.inspect_file(cut)
    end

    test "keeps version history, pins and images, byte for byte", %{
      admin: admin,
      user: user,
      dir: dir
    } do
      note = note_fixture(user, title: "with history")
      {:ok, _} = Notes.autosave(user, note.id, %{"body" => "edited"}, note.lock_version)
      :ok = Notes.close_edits(note.id, user.id)
      {:ok, true} = Notes.toggle_pin(user, note.id)
      png = <<0x89, "PNG\r\n", 0x1A, "\n", 0, 255, 10, 13>>
      {:ok, asset} = Notes.add_asset(user, note.id, %{filename: "a.png", data: png})

      {:ok, %{path: path, counts: counts}} = Backup.create(admin, dir)
      assert counts["note_versions"] == 2 and counts["note_assets"] == 1

      {:ok, _} = Notes.delete_note(user, note.id)
      assert {:ok, _} = Backup.restore(admin, path)

      assert {:ok, %{data: ^png}} = Notes.get_asset(user, note.id, asset.id)
      assert {:ok, %{pinned: true, body: "edited"}} = Notes.get_note(user, note.id)
      assert {:ok, [_, _]} = Notes.list_versions(user, note.id)
    end

    test "keeps the own order, the duplicate's origin and the system", %{
      admin: admin,
      user: user,
      dir: dir
    } do
      a = note_fixture(user, title: "A")
      b = note_fixture(user, title: "B")
      {:ok, copy} = Notes.duplicate_note(user, a.id)
      {:ok, _} = Notes.move_note(user, a.id, {:above, copy.id}, "newest")

      in_order = fn ->
        {:ok, page} = Notes.list_notes(user, %{"sort" => "mine"})
        Enum.map(page.entries, & &1.id)
      end

      assert in_order.() == [a.id, copy.id, b.id]
      {:ok, %{path: path}} = Backup.create(admin, dir)
      {:ok, _} = Notes.move_note(user, a.id, {:below, b.id}, "mine")
      assert {:ok, _} = Backup.restore(admin, path)

      assert in_order.() == [a.id, copy.id, b.id]
      assert {:ok, %{duplicate_of_title: "A"}} = Notes.get_note(user, copy.id)
      entry = Repo.one!(from e in Entry, where: e.action == "note_duplicate")
      assert entry.os == Notepad.Desktop.os()
    end

    test "a backup from release 0.6.1 (no order, duplicates or system) restores", %{
      admin: admin,
      user: user,
      dir: dir
    } do
      note = note_fixture(user, title: "from 0.6.1")
      {:ok, true} = Notes.toggle_pin(user, note.id)
      {:ok, %{path: path}} = Backup.create(admin, dir)
      new = %{"note_marks" => "position", "notes" => "duplicate_of_id", "activity_log" => "os"}

      rewrite(path, & &1, fn
        %{"t" => table, "r" => row} = line when is_map_key(new, table) ->
          assert is_map_key(row, new[table])
          %{line | "r" => Map.delete(row, new[table])}

        line ->
          line
      end)
      |> then(&File.write!(path, &1))

      assert {:ok, _} = Backup.restore(admin, path)
      assert {:ok, %{pinned: true, duplicate_of_id: nil}} = Notes.get_note(user, note.id)
      refute Notes.own_order?(user)
      # What was not recorded is not guessed.
      assert %{os: nil} = Repo.one!(from e in Entry, where: e.action == "note_create")
    end

    test "a backup from release 0.1.0 (no formatting, history or images) restores", %{
      admin: admin,
      user: user,
      dir: dir
    } do
      note_fixture(user, title: "old note", amount: "5.00")
      {:ok, %{path: path}} = Backup.create(admin, dir)
      old = Path.join(dir, "old.npbak")
      File.write!(old, as_old_backup(path))

      assert {:ok, %{schema_version: 20_261_216_000_004}} = Backup.inspect_file(old)
      assert {:ok, _} = Backup.restore(admin, old)

      assert %Note{title: "old note", lock_version: 1, content: nil, amount_paise: 500} =
               Repo.one!(from n in Note, where: n.title == "old note")

      # What the search looks in is worked out again.
      assert {:ok, %{total_count: 1}} = Notes.list_notes(admin, %{"q" => "OLD NOTE"})
    end

    test "a backup from a newer version is refused", %{admin: admin, dir: dir} do
      {:ok, %{path: path}} = Backup.create(admin, dir)
      newer = Path.join(dir, "newer.npbak")

      File.write!(
        newer,
        rewrite(
          path,
          fn header -> Map.put(header, "schema_version", 99_991_231_000_000) end,
          & &1
        )
      )

      assert {:error, message} = Backup.inspect_file(newer)
      assert message =~ "newer"
    end

    test "a missing file gives a plain message", %{admin: admin, dir: dir} do
      assert {:error, "That file does not exist."} =
               Backup.restore(admin, Path.join(dir, "nope.npbak"))
    end
  end

  describe "a backup with a password" do
    setup %{admin: admin, user: user, dir: dir} do
      note = note_fixture(user, title: "salary list")
      {:ok, %{path: path}} = Backup.create(admin, dir, "correct horse")
      %{note: note, path: path}
    end

    test "nothing in the file can be read, and the log says it has one", %{path: path, dir: dir} do
      data = File.read!(path)
      assert Backup.Crypt.encrypted?(path)
      assert :binary.match(data, "salary") == :nomatch
      # Not only packed either: no gzip data in it.
      refute match?(<<0x1F, 0x8B, _::binary>>, data)
      assert File.ls!(dir) == [Path.basename(path)]

      assert %{details: %{"password" => true}} =
               Repo.one!(from e in Entry, where: e.action == "backup")
    end

    test "restores with the password, typed on any system", %{
      admin: admin,
      user: user,
      note: note,
      path: path,
      dir: dir
    } do
      assert {:ok, %{path: ^path, counts: %{"notes" => 1}}} =
               Backup.inspect_file(path, "correct horse")

      {:ok, _} = Notes.delete_note(user, note.id)
      assert {:ok, _} = Backup.restore(admin, path, "correct horse")
      assert %Note{title: "salary list"} = Repo.get!(Note, note.id)

      # "é" as one character, and as "e" with an accent.
      {:ok, %{path: accent}} = Backup.create(admin, dir, "caf\u00e9 9876")
      assert {:ok, _} = Backup.inspect_file(accent, "cafe\u0301 9876")
    end

    test "is refused without the password or with a wrong one", %{admin: admin, path: path} do
      assert {:error, :password_needed} = Backup.inspect_file(path)
      assert {:error, :password_needed} = Backup.restore(admin, path, "")
      assert {:error, message} = Backup.restore(admin, path, "Correct horse")
      assert message =~ "password"
      assert Backup.list_backups(Backup.pre_restore_dir()) == []
    end

    test "leaves no readable copy behind", %{admin: admin, path: path} do
      {:ok, _} = Backup.inspect_file(path, "correct horse")
      {:error, _} = Backup.inspect_file(path, "wrong horse")
      {:ok, _} = Backup.restore(admin, path, "correct horse")
      work = Path.join([Application.fetch_env!(:notepad, :data_dir), "backups", "work"])
      assert File.ls!(work) == []
    end
  end

  describe "restore on a registered computer" do
    setup %{admin: admin} do
      service = RegistrationStub.start()

      {:ok, _} =
        Registration.start(admin, %{"email" => "owner@example.com", "consent" => "true"})

      {:ok, record, nil} = Registration.verify(admin, RegistrationStub.code())
      %{service: service, record: record}
    end

    test "keeps the registration and its key when the Admin is in the backup", %{
      admin: admin,
      service: service,
      dir: dir
    } do
      {:ok, %{path: path}} = Backup.create(admin, dir)
      before = Registration.get()
      assert {:ok, %{registration: :kept}} = Backup.restore(admin, path)

      kept = Registration.get()
      fields = Registration.Record.__schema__(:fields)
      assert Map.take(kept, fields) == Map.take(before, fields)
      assert [key] = RegistrationStub.keys(service)
      assert {:ok, %{id: id}} = Registration.check_key(key)
      assert id == admin.id
    end

    test "never gives it to another person with the same number and name", %{
      admin: admin,
      service: service,
      dir: dir
    } do
      {:ok, %{path: path}} = Backup.create(admin, dir)
      install = Registration.install_id()

      # The same row number and username, made at another moment: the first Admin
      # of another computer.
      rewrite(path, & &1, fn
        %{"t" => "users", "r" => %{"role" => "admin"} = row} = line ->
          %{line | "r" => %{row | "inserted_at" => "2026-01-01T08:00:00.000000Z"}}

        line ->
          line
      end)
      |> then(&File.write!(path, &1))

      assert {:ok, %{registration: :removed}} = Backup.restore(admin, path)
      assert Registration.get() == nil
      assert Repo.exists?(from e in Entry, where: e.action == "registration_removed")

      # Told to the service in the background, and free to register again.
      for pid <- Task.Supervisor.children(Notepad.TaskSupervisor) do
        ref = Process.monitor(pid)
        assert_receive {:DOWN, ^ref, :process, ^pid, _}, 5_000
      end

      assert {"DELETE", "/api/v1/registrations", _} = List.last(RegistrationStub.calls(service))
      assert Registration.install_id() != install
    end

    test "a restore that fails leaves it as it was", %{admin: admin, dir: dir} do
      {:ok, %{path: path}} = Backup.create(admin, dir)

      # An impossible value: the file is whole, but a row cannot be written.
      rewrite(path, & &1, fn
        %{"t" => "users", "r" => row} = line -> %{line | "r" => %{row | "role" => "nobody"}}
        line -> line
      end)
      |> then(&File.write!(path, &1))

      assert {:error, "The restore failed and nothing was changed."} = Backup.restore(admin, path)
      assert Registration.registered?()
    end
  end

  describe "daily automatic backup (FR-16)" do
    test "a backup that was cut off is made again once its claim has ended" do
      today = ~D[2026-12-03]
      File.mkdir_p!(Backup.auto_dir())
      part = Path.join(Backup.auto_dir(), "notepad-backup-2026-12-03_090000.npbak.part")
      File.write!(part, "half")

      claim = fn minutes ->
        at = DateTime.add(DateTime.utc_now(), -minutes, :minute)
        File.touch!(part, DateTime.to_unix(at))
        setting = %Setting{key: "auto_backup_claim", value: "gone", updated_at: at}
        Repo.insert!(setting, on_conflict: :replace_all, conflict_target: :key)
      end

      claim.(10)
      assert :in_progress = Daily.run(today)
      assert File.exists?(part)

      claim.(61)
      assert {:ok, _path} = Daily.run(today)
      refute File.exists?(part)
      assert :already_done = Daily.run(today)
      refute Repo.get(Setting, "auto_backup_claim")
    end

    test "a backup that failed is not counted as made" do
      # A file where the folder should be.
      File.mkdir_p!(Path.dirname(Backup.auto_dir()))
      File.write!(Backup.auto_dir(), "")
      assert {:error, _} = Daily.run(~D[2026-12-04])

      File.rm!(Backup.auto_dir())
      assert {:ok, _} = Daily.run(~D[2026-12-04])
    end

    test "makes one backup a day and keeps the newest 7" do
      dir = Backup.auto_dir()

      assert {:ok, path} = Notepad.Backup.Daily.run(~D[2026-12-01])
      assert Path.dirname(path) == dir
      assert :already_done = Notepad.Backup.Daily.run(~D[2026-12-01])

      # Pretend older days already have backups, named as before the rename:
      # the new notepad-backup-… files must still count as the newest.
      for day <- 1..9 do
        File.write!(Path.join(dir, "notepad-poc-backup-2026-11-0#{day}_010000.npbak"), "old")
      end

      assert {:ok, _} = Notepad.Backup.Daily.run(~D[2026-12-02])
      files = Backup.list_backups(dir)
      assert length(files) == 7
      assert Enum.any?(files, &(&1.path == path))
      refute Enum.any?(files, &(&1.name =~ "2026-11-01"))
    end
  end

  describe "CSV export (FR-18)" do
    test "an Admin exports every note; a User only their own", %{
      admin: admin,
      user: user,
      dir: dir
    } do
      note_fixture(user, title: "Tea, \"masala\"", amount: "1234.50", body: "line one\nline two")
      note_fixture(admin, title: "admin note")

      assert {:ok, %{path: path, count: 2}} =
               Export.export(admin, %{format: :csv, scope: :all, folder: dir})

      # Several notes: a .zip holding one CSV file per note.
      {:ok, entries} = :zip.unzip(String.to_charlist(path), [:memory])
      assert length(entries) == 2

      files =
        for {_name, csv} <- entries do
          assert "﻿" <> _ = csv

          csv
          |> String.trim_leading("﻿")
          |> Notepad.Export.CSV.parse_string(skip_headers: false)
        end

      assert Enum.any?(files, fn rows ->
               ["Title", "Tea, \"masala\""] in rows and ["Amount (₹)", "1234.50"] in rows and
                 ["line one"] in rows and ["line two"] in rows
             end)

      assert {:ok, %{count: 1}} =
               Export.export(user, %{
                 format: "csv",
                 scope: :all,
                 folder: tmp_folder("user-export")
               })
    end
  end

  # Rewrites a backup as release 0.1.0 would have written it.
  defp as_old_backup(path) do
    new_tables = ~w(note_versions note_marks note_assets)

    rewrite(
      path,
      fn header ->
        header
        |> Map.put("schema_version", 20_261_216_000_004)
        |> Map.update!("counts", &Map.drop(&1, new_tables))
      end,
      fn
        %{"t" => table} when table in ~w(note_versions note_marks note_assets) ->
          nil

        %{"t" => "notes", "r" => row} = line ->
          %{line | "r" => Map.drop(row, ~w(content lock_version updated_by_id))}

        line ->
          line
      end
    )
  end

  # Applies the functions to the header and each row line, then writes a
  # fresh checksum.
  defp rewrite(path, header_fun, row_fun) do
    [header | rows] =
      path |> File.read!() |> :zlib.gunzip() |> String.split("\n", trim: true) |> Enum.drop(-1)

    lines =
      [Jason.encode!(header_fun.(Jason.decode!(header)))] ++
        (rows
         |> Enum.map(&row_fun.(Jason.decode!(&1)))
         |> Enum.reject(&is_nil/1)
         |> Enum.map(&Jason.encode!/1))

    text = Enum.map_join(lines, &(&1 <> "\n"))
    sum = :crypto.hash(:sha256, text) |> Base.encode16(case: :lower)
    :zlib.gzip(text <> Jason.encode!(%{"sha256" => sum}) <> "\n")
  end
end
