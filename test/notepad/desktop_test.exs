defmodule Notepad.DesktopTest do
  use Notepad.DataCase

  import Ecto.Query
  alias Notepad.{Audit, Desktop, Repo}
  alias Notepad.Audit.Entry

  test "names each system the app runs on" do
    assert Desktop.os_name({:win32, :nt}) == "windows"
    assert Desktop.os_name({:unix, :darwin}) == "macos"
    assert Desktop.os_name({:unix, :linux}) == "linux"
    assert Desktop.os() == Desktop.os_name(:os.type())
  end

  test "every entry in the activity log carries the system" do
    user = user_fixture()
    note_fixture(user)
    Audit.log(user, "sign_in")
    entries = Repo.all(from e in Entry, where: e.username == ^user.username)
    assert length(entries) >= 2
    assert Enum.all?(entries, &(&1.os == Desktop.os()))
  end
end
