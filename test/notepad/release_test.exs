defmodule Notepad.ReleaseTest do
  @moduledoc "The support recovery tool (change request D)."
  use Notepad.DataCase

  import ExUnit.CaptureIO

  alias Notepad.{Accounts, Release, Repo}
  alias Notepad.Accounts.{TempPassword, User}
  alias Notepad.Audit.Entry

  defp run(argv, input \\ "") do
    capture_io(input, fn -> send(self(), {:code, Release.run_recover_admin(argv)}) end)
    |> then(fn out ->
      assert_received {:code, code}
      {code, out}
    end)
  end

  defp temp_in(out) do
    [temp] = Regex.run(~r/[A-Z]{4,6}-[2-9]{4}-[A-Z]{4,6}/, out)
    temp
  end

  test "says so when Notepad has not been set up" do
    assert {1, out} = run(["--user", "anyone"])
    assert out =~ "has not been set up yet"
  end

  test "--user gives that Admin a temporary password" do
    admin = admin_fixture(%{"username" => "boss"})
    Repo.update_all(from(u in User, where: u.id == ^admin.id), set: [active: false])

    assert {0, out} = run(["--user", "boss"])
    temp = temp_in(out)
    assert temp =~ TempPassword.format()
    assert out =~ "Everyone has been signed out."
    assert {:ok, %User{active: true}} = Accounts.authenticate("boss", temp)
    assert Repo.get_by!(Entry, action: "admin_recovery").details["username"] == "boss"
  end

  test "refuses a user who is not an Admin" do
    admin_fixture()
    user_fixture(%{"username" => "ravi"})
    assert {1, out} = run(["--user", "ravi"])
    assert out =~ "not an Admin"
    refute Repo.get_by!(User, username: "ravi").must_change_password
  end

  test "--new is refused while an Admin is active" do
    admin_fixture()
    assert {1, out} = run(["--new", "rescue"])
    assert out =~ "An Admin can still sign in"
    refute Repo.get_by(User, username: "rescue")
  end

  test "asks which Admin, then for confirmation" do
    admin_fixture(%{"username" => "anu"})
    admin_fixture(%{"username" => "boss"})

    assert {0, out} = run([], "2\ny\n")
    assert out =~ "1. anu"
    assert out =~ "2. boss"
    # A new Admin is offered only when no Admin can sign in.
    refute out =~ "n. A new Admin"
    assert {:ok, %User{username: "boss"}} = Accounts.authenticate("boss", temp_in(out))
  end

  test "changes nothing unless confirmed" do
    admin_fixture(%{"username" => "boss"})
    assert {1, out} = run([], "1\n\n")
    assert out =~ "Nothing was changed."
    refute Repo.get_by!(User, username: "boss").must_change_password
  end

  test "offers a new Admin when every Admin is switched off" do
    admin = admin_fixture(%{"username" => "boss"})
    Repo.update_all(from(u in User, where: u.id == ^admin.id), set: [active: false])

    assert {0, out} = run([], "n\nrescue\ny\n")
    assert out =~ "boss  (switched off)"
    assert {:ok, %User{role: :admin}} = Accounts.authenticate("rescue", temp_in(out))
  end

  test "explains its options" do
    assert {0, out} = run(["--help"])
    assert out =~ "Usage: osworks-notepad recover-admin"

    err =
      capture_io(:stderr, fn -> send(self(), {:code, Release.run_recover_admin(["--what"])}) end)

    assert_received {:code, 2}
    assert err =~ "Usage:"
  end

  # CR-D1: the wrapper refuses to run without administrator rights.
  test "osworks-notepad recover-admin needs administrator rights" do
    {uid, 0} = System.cmd("id", ["-u"])

    if String.trim(uid) != "0" do
      script = Path.expand("../../packaging/osworks-notepad", __DIR__)

      assert {out, 1} =
               System.cmd("sh", [script, "recover-admin"], stderr_to_stdout: true)

      assert out =~ "Run it with administrator rights"
    end
  end
end
