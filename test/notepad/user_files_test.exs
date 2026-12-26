defmodule Notepad.UserFilesTest do
  # Not async: the window and the channel to it have fixed names.
  use Notepad.DataCase, async: false
  @moduletag :capture_log

  alias Notepad.{Backup, Drives, Export, PretendWindow, UserFiles}
  alias Notepad.Backup.Daily

  setup do
    File.rm_rf!(Backup.pre_restore_dir())
    File.rm_rf!(Backup.auto_dir())
    %{dir: tmp_folder("chosen")}
  end

  describe "without a window for it (Linux, macOS)" do
    test "a file is saved under a free name, once it is complete", %{dir: dir} do
      assert UserFiles.places() == :here
      write = fn path -> {File.write!(path, "new"), path} end

      for name <- ["Rent.pdf", "Rent (2).pdf"] do
        path = Path.join(dir, name)

        assert {:ok, ^path, part} =
                 UserFiles.save(dir, "Rent.pdf", fn path ->
                   {:ok, path} = write.(path)
                   {:ok, path}
                 end)

        assert part == path <> ".part"
        assert File.read!(path) == "new"
      end

      assert {:error, :no} =
               UserFiles.save(dir, "Rent.pdf", fn path ->
                 {:ok, _} = write.(path)
                 {:error, :no}
               end)

      assert length(File.ls!(dir)) == 2, "nothing is left of a file that was not finished"
    end

    test "only a file that is there is opened", %{dir: dir} do
      path = Path.join(dir, "a.npbak")
      File.write!(path, "backup")
      assert UserFiles.open(path, &File.read!/1) == {:ok, "backup"}
      assert UserFiles.open(dir, &File.read!/1) == {:error, :enoent}
      assert UserFiles.open("a.npbak", &File.read!/1) == {:error, :enoent}
    end

    test "a folder has to be chosen and there", %{dir: dir} do
      assert UserFiles.check_folder(dir) == :ok
      assert {:error, "Choose a folder first." <> _} = UserFiles.check_folder(nil)
      assert {:error, "Choose a folder first." <> _} = UserFiles.check_folder("Documents")
      assert {:error, "That folder" <> _} = UserFiles.check_folder(Path.join(dir, "gone"))
    end
  end

  describe "through the window (Windows)" do
    test "a backup is saved in the chosen folder and restored from it", %{dir: dir} do
      handover = PretendWindow.start()
      admin = admin_fixture(username: "admin")
      note = note_fixture(admin, title: "before")

      assert {:ok, %{path: path}} = Backup.create(admin, dir, "a long password")
      assert_receive {:window, %{"do" => "check", "folder" => ^dir}}
      assert_receive {:window, %{"do" => "save", "from" => from, "folder" => ^dir}}
      assert Path.dirname(from) == Path.join(handover, "out")
      assert File.ls!(dir) == [Path.basename(path)]

      {:ok, _} = Notepad.Notes.delete_note(admin, note.id)
      assert {:error, :password_needed} = Backup.inspect_file(path)
      assert {:ok, %{path: ^path}} = Backup.inspect_file(path, "a long password")

      assert {:ok, %{pre_restore_path: pre}} = Backup.restore(admin, path, "a long password")
      assert_receive {:window, %{"do" => "open", "path" => ^path, "to" => to}}
      assert Path.dirname(to) == Path.join(handover, "in")
      assert Repo.exists?(from n in Notepad.Notes.Note, where: n.title == "before")

      # The copy saved before the restore is the app's own.
      assert Path.dirname(pre) == Backup.pre_restore_dir() and File.exists?(pre)
      refute_received {:window, %{"do" => "save"}}
      assert_handover_empty(handover)
    end

    test "an export is saved in the chosen folder", %{dir: dir} do
      handover = PretendWindow.start()
      user = user_fixture()
      note = note_fixture(user, title: "Rent")
      export = &Export.export(user, %{format: "csv", scope: &1, folder: dir})

      name = "#{note.id} - Rent.csv"
      File.write!(Path.join(dir, name), "older")
      assert {:ok, %{path: path, count: 1}} = export.({:note, note.id})
      assert path == Path.join(dir, "#{note.id} - Rent (2).csv")
      assert File.read!(path) =~ "Rent"
      assert File.read!(Path.join(dir, name)) == "older"
      assert_handover_empty(handover)
    end

    test "the app opens its own daily backups itself" do
      PretendWindow.start()
      admin = admin_fixture()
      File.mkdir_p!(Backup.auto_dir())
      assert {:ok, %{path: path}} = Backup.create(:system, Backup.auto_dir())
      assert {:ok, _} = Backup.inspect_file(path)
      assert {:ok, _} = Backup.restore(admin, path)
      refute_received {:window, _}
    end

    # On Windows the data folder is C:\ProgramData/OSNotepad, and Path.expand/1
    # makes c:/ProgramData/OSNotepad of it. Here "data/." stands for the first.
    test "the app knows its own folders however the data folder is written" do
      data = Application.fetch_env!(:notepad, :data_dir)
      on_exit(fn -> Application.put_env(:notepad, :data_dir, data) end)
      Application.put_env(:notepad, :data_dir, Path.join(data, "."))
      refute Backup.auto_dir() == Path.expand(Backup.auto_dir())

      PretendWindow.start()
      admin = admin_fixture()
      assert {:ok, path} = Daily.run()
      assert {:ok, _} = Backup.inspect_file(path)
      assert {:ok, %{pre_restore_path: pre}} = Backup.restore(admin, path)
      assert File.exists?(pre)
      refute_received {:window, _}
    end

    test "the window's errors become plain messages", %{dir: dir} do
      errors = %{"save" => "enospc", "open" => "eacces"}

      handover =
        PretendWindow.start(fn %{"do" => what} ->
          if reason = errors[what], do: %{error: reason}, else: :default
        end)

      admin = admin_fixture()
      note = note_fixture(admin)

      assert Backup.create(admin, dir) == {:error, "The drive is full."}

      assert {:error, "The file could not be written (no space left on device)."} =
               Export.export(admin, %{format: "csv", scope: {:note, note.id}, folder: dir})

      assert {:error, "You do not have permission to open that file."} =
               Backup.inspect_file(Path.join(dir, "a.npbak"))

      assert {:error, "That folder does not exist." <> _} =
               Backup.create(admin, Path.join(dir, "gone"))

      assert_handover_empty(handover)
    end

    test "the person's home folder and drives come from the window" do
      PretendWindow.start()
      assert Drives.home() == "C:\\Users\\uma"
      assert Drives.list() == [%{name: "E:", path: "E:/"}]
    end

    test "a window that does not know the answer is no reason to stop" do
      PretendWindow.start(fn _ -> %{error: "something new"} end)
      assert Drives.list() == []
      assert Drives.home() == nil
      assert UserFiles.open("/a.npbak", & &1) == {:error, :eio}
    end
  end

  defp assert_handover_empty(dir) do
    for name <- ["in", "out"], do: assert(File.ls!(Path.join(dir, name)) == [])
  end
end
