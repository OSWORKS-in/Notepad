defmodule Notepad.AccountsTest do
  use Notepad.DataCase

  import Ecto.Query
  alias Notepad.{Accounts, Repo}
  alias Notepad.Accounts.{Session, User}
  alias Notepad.Audit.Entry

  describe "first run (FR-01, NFR-09)" do
    test "there are no users until the first Admin is created" do
      assert Accounts.first_run?()

      assert {:ok, %User{role: :admin} = admin} =
               Accounts.create_first_admin(%{
                 "username" => "Owner",
                 "password" => valid_password(),
                 "password_confirmation" => valid_password()
               })

      assert admin.username == "owner"
      refute Accounts.first_run?()
      assert Repo.exists?(from e in Entry, where: e.action == "setup")
    end

    test "setup is refused once any user exists" do
      user_fixture()

      assert {:error, :already_set_up} =
               Accounts.create_first_admin(%{
                 "username" => "intruder",
                 "password" => valid_password()
               })

      refute Repo.get_by(User, username: "intruder")
    end

    test "the role cannot be smuggled into setup as anything but admin" do
      {:ok, admin} =
        Accounts.create_first_admin(%{
          "username" => "boss",
          "password" => valid_password(),
          "role" => "user"
        })

      assert admin.role == :admin
    end
  end

  describe "passwords (FR-02)" do
    test "are stored as bcrypt hashes, never as text" do
      user = user_fixture()
      assert "$2b$" <> _ = user.hashed_password
      refute user.hashed_password =~ valid_password()
      assert Repo.get!(User, user.id).password == nil
    end

    test "must be at least 8 characters and confirmed when a confirmation is sent" do
      changeset = Accounts.change_new_user(%{"username" => "abc", "password" => "short"})
      assert "must be at least 8 characters" in errors_on(changeset).password

      changeset =
        Accounts.change_new_user(%{
          "username" => "abc",
          "password" => valid_password(),
          "password_confirmation" => "different"
        })

      assert errors_on(changeset).password_confirmation != []
    end
  end

  describe "authenticate/2 and lockout (FR-03)" do
    setup do
      %{user: user_fixture(username: "meena")}
    end

    test "signs in with the right password, case-insensitive username", %{user: user} do
      assert {:ok, %User{id: id}} = Accounts.authenticate(" MEENA ", valid_password())
      assert id == user.id
    end

    test "a wrong password and an unknown user give the same answer" do
      assert {:error, :invalid} = Accounts.authenticate("meena", "wrong password")
      assert {:error, :invalid} = Accounts.authenticate("nobody", "wrong password")
    end

    test "5 failures lock the username for 5 minutes, even with the right password" do
      for _ <- 1..4, do: assert({:error, :invalid} = Accounts.authenticate("meena", "nope nope"))
      assert {:error, {:locked, until}} = Accounts.authenticate("meena", "nope nope")

      seconds = DateTime.diff(until, DateTime.utc_now())
      assert seconds in 295..300

      assert {:error, {:locked, _}} = Accounts.authenticate("meena", valid_password())
    end

    test "the lock ends after its time" do
      for _ <- 1..5, do: Accounts.authenticate("meena", "nope nope")

      Repo.update_all(Notepad.Accounts.LoginAttempt,
        set: [locked_until: DateTime.add(DateTime.utc_now(), -1, :second)]
      )

      assert {:ok, _} = Accounts.authenticate("meena", valid_password())
    end

    test "a success resets the failure count" do
      for _ <- 1..4, do: Accounts.authenticate("meena", "nope nope")
      assert {:ok, _} = Accounts.authenticate("meena", valid_password())
      for _ <- 1..4, do: assert({:error, :invalid} = Accounts.authenticate("meena", "nope nope"))
    end

    test "unknown usernames lock too, so locking does not reveal which names exist" do
      for _ <- 1..4, do: Accounts.authenticate("ghost", "x")
      assert {:error, {:locked, _}} = Accounts.authenticate("ghost", "x")
    end

    test "every attempt is logged" do
      Accounts.authenticate("meena", "nope nope")
      Accounts.authenticate("meena", valid_password())
      actions = Repo.all(from e in Entry, where: e.username == "meena", select: e.action)
      assert "sign_in_failed" in actions
      assert "sign_in" in actions
    end
  end

  describe "sessions and idle sign-out (FR-04)" do
    test "a session works until 15 minutes without activity" do
      user = user_fixture()
      token = Accounts.create_session(user)
      assert {:ok, %User{}} = Accounts.session_user(token)

      Repo.update_all(Session,
        set: [last_seen_at: DateTime.add(DateTime.utc_now(), -14 * 60, :second)]
      )

      assert {:ok, _} = Accounts.session_user(token)

      Repo.update_all(Session,
        set: [last_seen_at: DateTime.add(DateTime.utc_now(), -15 * 60, :second)]
      )

      assert {:error, :expired} = Accounts.session_user(token)
      assert {:error, :invalid} = Accounts.session_user(token)

      # The idle sign-out is in the activity log once.
      assert [%{action: "sign_out", details: %{"reason" => "idle"}}] =
               Repo.all(
                 from a in Entry,
                   where: a.user_id == ^user.id and a.action == "sign_out"
               )
    end

    test "touching keeps the session alive" do
      user = user_fixture()
      token = Accounts.create_session(user)

      Repo.update_all(Session,
        set: [last_seen_at: DateTime.add(DateTime.utc_now(), -10 * 60, :second)]
      )

      assert {:ok, _} = Accounts.session_user(token, touch: true)
      assert DateTime.diff(DateTime.utc_now(), Repo.one!(Session).last_seen_at) < 5
    end

    test "sign out ends the session" do
      token = Accounts.create_session(user_fixture())
      Accounts.delete_session(token)
      assert {:error, :invalid} = Accounts.session_user(token)
    end

    test "garbage tokens are refused" do
      assert {:error, :invalid} = Accounts.session_user(nil)
      assert {:error, :invalid} = Accounts.session_user("not a token")
    end
  end

  describe "user management (FR-05)" do
    setup do
      %{admin: admin_fixture(), user: user_fixture(username: "ravi")}
    end

    test "an Admin creates users; a User cannot", %{admin: admin, user: user} do
      attrs = %{"username" => "new.person", "password" => valid_password(), "role" => "user"}
      assert {:ok, %User{username: "new.person"}} = Accounts.create_user(admin, attrs)

      assert {:error, :forbidden} =
               Accounts.create_user(user, %{attrs | "username" => "sneaky", "role" => "admin"})

      refute Repo.get_by(User, username: "sneaky")
    end

    test "usernames are unique", %{admin: admin} do
      assert {:error, changeset} =
               Accounts.create_user(admin, %{
                 "username" => "RAVI",
                 "password" => valid_password(),
                 "role" => "user"
               })

      assert errors_on(changeset).username != []
    end

    test "a deactivated user cannot sign in and is signed out", %{admin: admin, user: user} do
      token = Accounts.create_session(user)
      assert {:ok, %User{active: false}} = Accounts.set_active(admin, user.id, false)

      assert {:error, :inactive} = Accounts.authenticate("ravi", valid_password())
      assert {:error, :invalid} = Accounts.session_user(token)

      assert {:ok, %User{active: true}} = Accounts.set_active(admin, user.id, true)
      assert {:ok, _} = Accounts.authenticate("ravi", valid_password())
    end

    test "an Admin cannot switch off their own account", %{admin: admin} do
      assert {:error, :self} = Accounts.set_active(admin, admin.id, false)
    end

    test "a User cannot deactivate anyone", %{admin: admin, user: user} do
      assert {:error, :forbidden} = Accounts.set_active(user, admin.id, false)
      assert Repo.get!(User, admin.id).active
    end

    test "an Admin resets a password; old sessions end", %{admin: admin, user: user} do
      token = Accounts.create_session(user)
      new = "a brand new pass"

      assert {:ok, _} =
               Accounts.reset_password(admin, user.id, %{
                 "password" => new,
                 "password_confirmation" => new
               })

      assert {:error, :invalid} = Accounts.session_user(token)
      assert {:error, :invalid} = Accounts.authenticate("ravi", valid_password())
      assert {:ok, _} = Accounts.authenticate("ravi", new)
    end

    test "a User changes their own password only with the current one", %{user: user} do
      new = "another good one"
      attrs = %{"password" => new, "password_confirmation" => new}

      assert {:error, :wrong_password} = Accounts.change_own_password(user, "wrong", attrs)
      assert {:ok, _} = Accounts.change_own_password(user, valid_password(), attrs)
      assert {:ok, _} = Accounts.authenticate("ravi", new)
    end
  end
end
