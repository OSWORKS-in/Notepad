defmodule Notepad.AccountsTemporaryTest do
  @moduledoc "Change request A and D: temporary passwords and the recovery tool's core."
  use Notepad.DataCase

  alias Notepad.{Accounts, Repo}
  alias Notepad.Accounts.{Session, TempPassword, User}
  alias Notepad.Audit.Entry

  setup do
    %{admin: admin_fixture(%{"username" => "boss"}), user: user_fixture(username: "ravi")}
  end

  defp log(action), do: Repo.all(from(e in Entry, where: e.action == ^action, order_by: e.id))

  defp no_entry_contains?(temp) do
    Repo.all(Entry) |> Enum.all?(&(not (inspect(&1.details) =~ temp)))
  end

  describe "reset_password/2 (CR-A1, A6, A7)" do
    test "gives a temporary password, ends sessions and logs no password", %{
      admin: admin,
      user: user
    } do
      token = Accounts.create_session(user)
      assert {:ok, _, temp} = Accounts.reset_password(admin, user.id)

      assert temp =~ TempPassword.format()

      assert %User{must_change_password: true, temporary_password_until: until} =
               Repo.get!(User, user.id)

      assert DateTime.diff(until, DateTime.utc_now(), :day) in 6..7
      assert {:error, :invalid} = Accounts.session_user(token)

      assert [%Entry{username: "boss", details: %{"username" => "ravi"}}] = log("password_reset")
      assert no_entry_contains?(temp)
    end
  end

  describe "signing in with a temporary password (CR-A2)" do
    setup %{admin: admin, user: user} do
      {:ok, _, temp} = Accounts.reset_password(admin, user.id)
      %{temp: temp}
    end

    test "works once, in any case", %{temp: temp} do
      assert {:ok, %User{must_change_password: true}} =
               Accounts.authenticate("ravi", String.downcase(temp))

      assert {:error, :temporary_expired} = Accounts.authenticate("ravi", temp)

      assert [%Entry{details: %{"reason" => "temporary password used or expired"}}] =
               log("sign_in_failed")
    end

    test "stops working after 7 days", %{user: user, temp: temp} do
      past = DateTime.add(DateTime.utc_now(), -1, :second)

      Repo.update_all(from(u in User, where: u.id == ^user.id),
        set: [temporary_password_until: past]
      )

      assert {:error, :temporary_expired} = Accounts.authenticate("ravi", temp)
    end

    test "the old password no longer works", _ do
      assert {:error, :invalid} = Accounts.authenticate("ravi", valid_password())
    end

    test "lower case only matches a temporary password, not an ordinary one", %{admin: admin} do
      user_fixture(username: "kumar", password: "Mixed Case 99")
      assert {:error, :invalid} = Accounts.authenticate("kumar", "mixed case 99")
      assert {:ok, _} = Accounts.authenticate("boss", valid_password())
      assert admin
    end
  end

  describe "set_password_after_reset/2 (CR-A3, A4, A6)" do
    setup %{admin: admin, user: user} do
      {:ok, _, temp} = Accounts.reset_password(admin, user.id)
      {:ok, user} = Accounts.authenticate("ravi", temp)
      %{temp: temp, user: user}
    end

    test "refuses the temporary password as the new one", %{user: user, temp: temp} do
      for typed <- [temp, String.downcase(temp)] do
        assert {:error, changeset} =
                 Accounts.set_password_after_reset(user, %{
                   "password" => typed,
                   "password_confirmation" => typed
                 })

        assert "choose a password that is different from the temporary one" in errors_on(
                 changeset
               ).password
      end
    end

    test "applies the usual rules", %{user: user} do
      assert {:error, changeset} =
               Accounts.set_password_after_reset(user, %{
                 "password" => "short",
                 "password_confirmation" => "short"
               })

      assert errors_on(changeset).password != []
    end

    test "sets the password, clears the flags and logs password_set", %{user: user, temp: temp} do
      new = "my own password 7"

      assert {:ok, %User{must_change_password: false, temporary_password_until: nil}} =
               Accounts.set_password_after_reset(user, %{
                 "password" => new,
                 "password_confirmation" => new
               })

      assert {:ok, %User{must_change_password: false}} = Accounts.authenticate("ravi", new)
      assert {:error, :invalid} = Accounts.authenticate("ravi", temp)
      assert [%Entry{username: "ravi", details: details}] = log("password_set")
      assert details == %{}
      assert no_entry_contains?(new)
    end

    test "is refused once the password is set", %{admin: admin} do
      assert {:error, :forbidden} =
               Accounts.set_password_after_reset(admin, %{
                 "password" => "anything long",
                 "password_confirmation" => "anything long"
               })
    end
  end

  describe "create_user/2 (CR-A5)" do
    test "gives the new user a temporary password", %{admin: admin} do
      assert {:ok, %User{username: "neha"}, temp} =
               Accounts.create_user(admin, %{"username" => "neha", "role" => "user"})

      assert temp =~ TempPassword.format()
      assert {:ok, %User{must_change_password: true}} = Accounts.authenticate("neha", temp)
    end
  end

  describe "recover_admin/2 (CR-D2, D3)" do
    test "an existing Admin: reactivated, temporary password, everyone signed out", %{
      admin: admin,
      user: user
    } do
      Repo.update_all(from(u in User, where: u.id == ^admin.id), set: [active: false])
      Accounts.create_session(admin)
      Accounts.create_session(user)

      assert {:ok, %User{username: "boss", active: true}, temp} =
               Accounts.recover_admin({:existing, "BOSS"}, "technician")

      assert Repo.aggregate(Session, :count) == 0
      assert {:ok, %User{must_change_password: true}} = Accounts.authenticate("boss", temp)

      assert [%Entry{username: "system", user_id: nil, details: details}] = log("admin_recovery")
      assert details == %{"username" => "boss", "os_user" => "technician", "created" => false}
      assert no_entry_contains?(temp)
    end

    test "a new Admin only when no Admin is active", %{admin: admin} do
      assert {:error, :admin_active} = Accounts.recover_admin({:new, "rescue"}, "tech")
      refute Repo.get_by(User, username: "rescue")

      Repo.update_all(from(u in User, where: u.id == ^admin.id), set: [active: false])

      assert {:ok, %User{username: "rescue", role: :admin}, _temp} =
               Accounts.recover_admin({:new, "rescue"}, "tech")

      assert [%Entry{details: %{"created" => true}}] = log("admin_recovery")
    end

    test "refuses a user who is not an Admin, or nobody" do
      assert {:error, :not_admin} = Accounts.recover_admin({:existing, "ravi"}, "tech")
      assert {:error, :not_found} = Accounts.recover_admin({:existing, "ghost"}, "tech")
      refute Repo.get_by(User, username: "ravi").must_change_password
      assert log("admin_recovery") == []
    end

    test "active_admin_count/0 and list_admins/0", %{admin: admin} do
      assert Accounts.active_admin_count() == 1
      admin_fixture(%{"username" => "another"})
      assert Accounts.active_admin_count() == 2
      assert Enum.map(Accounts.list_admins(), & &1.username) == ["another", "boss"]
      assert admin
    end
  end
end
