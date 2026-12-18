defmodule Notepad.DrivesTest do
  use ExUnit.Case, async: true

  alias Notepad.Drives

  describe "windows_drives/2" do
    test "offers the ready drive letters from D: on, without the system drive" do
      ready = MapSet.new(["C:/", "D:/", "E:/", "Z:/"])

      assert Drives.windows_drives("C:", &MapSet.member?(ready, &1)) == [
               %{name: "D:", path: "D:/"},
               %{name: "E:", path: "E:/"},
               %{name: "Z:", path: "Z:/"}
             ]
    end

    test "leaves out the system drive however it is written" do
      assert Drives.windows_drives("d:\\", fn _ -> true end) |> Enum.map(& &1.name) ==
               Enum.map(?E..?Z, &<<&1, ?:>>)
    end

    test "is empty when no drive is ready" do
      assert Drives.windows_drives("C:", fn _ -> false end) == []
    end
  end

  describe "mac_volumes/1" do
    @tag :tmp_dir
    test "offers mounted volumes, not the startup disk link or system volumes", %{
      tmp_dir: dir
    } do
      for name <- [
            "USB STICK",
            "Backup Disk",
            ".timemachine",
            "com.apple.TimeMachine.localsnapshots"
          ],
          do: File.mkdir_p!(Path.join(dir, name))

      # The startup disk appears in /Volumes as a link to /.
      File.ln_s!("/", Path.join(dir, "Macintosh HD"))
      File.write!(Path.join(dir, "stray-file"), "")

      assert Drives.mac_volumes(dir) == [
               %{name: "Backup Disk", path: Path.join(dir, "Backup Disk")},
               %{name: "USB STICK", path: Path.join(dir, "USB STICK")}
             ]
    end

    test "is empty when the folder does not exist" do
      assert Drives.mac_volumes("/no/such/volumes") == []
    end
  end

  test "the example backup path suits this OS" do
    assert Drives.example_path() =~ "notepad-backup-"
  end
end
