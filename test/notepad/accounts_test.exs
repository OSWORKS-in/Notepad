defmodule Notepad.AccountsTest do
  use Notepad.DataCase

  import Ecto.Query
  alias Notepad.{Accounts, Repo}
  alias Notepad.Accounts.{LoginAttempt, Session, User}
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

    test "a lock made under another computer login does not lock this one" do
      now = DateTime.utc_now()

      Repo.insert!(%LoginAttempt{
        username: "meena",
        os_user: "someone-else",
        failed_count: 0,
        locked_until: DateTime.add(now, 300, :second),
        updated_at: now
      })

      assert {:ok, _} = Accounts.authenticate("meena", valid_password())
      assert Repo.exists?(from a in LoginAttempt, where: a.os_user == "someone-else")
    end

    test "a reset by an Admin ends every lock of that name", %{user: user} do
      for _ <- 1..5, do: Accounts.authenticate("meena", "nope nope")
      now = DateTime.utc_now()

      Repo.insert!(%LoginAttempt{
        username: "meena",
        os_user: "someone-else",
        locked_until: DateTime.add(now, 300, :second),
        updated_at: now
      })

      {:ok, _, temp} = Accounts.reset_password(admin_fixture(), user.id)

      refute Repo.exists?(from a in LoginAttempt, where: a.username == "meena")
      assert {:ok, _} = Accounts.authenticate("meena", temp)
    end

    test "counters older than a day are deleted, a lock that still runs is not" do
      now = DateTime.utc_now()
      old = DateTime.add(now, -2 * 24 * 60 * 60, :second)

      Repo.insert!(%LoginAttempt{username: "old", failed_count: 2, updated_at: old})

      Repo.insert!(%LoginAttempt{
        username: "locked",
        locked_until: DateTime.add(now, 60, :second),
        updated_at: old
      })

      Accounts.authenticate("ghost", "x")
      names = Repo.all(from a in LoginAttempt, select: a.username, order_by: a.username)
      assert names == ["ghost", "locked"]
    end

    test "nobody can lock the recovery key or a password form from the sign-in page" do
      for _ <- 1..5, do: Accounts.authenticate("#recovery-key", "x")
      assert :ok = Accounts.lock_status("#recovery-key", DateTime.utc_now())
      refute Repo.exists?(from a in LoginAttempt, where: like(a.username, "#%"))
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
      attrs = %{"username" => "new.person", "role" => "user"}

      assert {:ok, %User{username: "new.person", must_change_password: true}, _temp} =
               Accounts.create_user(admin, attrs)

      assert {:error, :forbidden} =
               Accounts.create_user(user, %{attrs | "username" => "sneaky", "role" => "admin"})

      refute Repo.get_by(User, username: "sneaky")
    end

    test "usernames are unique", %{admin: admin} do
      assert {:error, changeset} =
               Accounts.create_user(admin, %{"username" => "RAVI", "role" => "user"})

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

      assert {:ok, _, temp} = Accounts.reset_password(admin, user.id)

      assert {:error, :invalid} = Accounts.session_user(token)
      assert {:error, :invalid} = Accounts.authenticate("ravi", valid_password())
      assert {:ok, _} = Accounts.authenticate("ravi", temp)
    end

    test "a User cannot reset anyone, and an Admin not themselves", %{admin: admin, user: user} do
      assert {:error, :forbidden} = Accounts.reset_password(user, admin.id)
      assert {:error, :self} = Accounts.reset_password(admin, admin.id)
      refute Repo.get!(User, admin.id).must_change_password
    end

    test "a User changes their own password only with the current one", %{user: user} do
      new = "another good one"
      attrs = %{"password" => new, "password_confirmation" => new}

      assert {:error, :wrong_password} = Accounts.change_own_password(user, "wrong", attrs)
      assert {:ok, _} = Accounts.change_own_password(user, valid_password(), attrs)
      assert {:ok, _} = Accounts.authenticate("ravi", new)
    end

    test "a new password ends the user's other sessions, not this one", %{user: user} do
      here = Accounts.create_session(user)
      elsewhere = Accounts.create_session(user)
      Phoenix.PubSub.subscribe(Notepad.PubSub, Accounts.live_socket_id(elsewhere))
      Phoenix.PubSub.subscribe(Notepad.PubSub, Accounts.live_socket_id(here))
      new = "another good one"
      attrs = %{"password" => new, "password_confirmation" => new}

      assert {:ok, _} = Accounts.change_own_password(user, valid_password(), attrs, keep: here)

      assert {:ok, _} = Accounts.session_user(here)
      assert {:error, :invalid} = Accounts.session_user(elsewhere)
      topic = Accounts.live_socket_id(elsewhere)
      assert_receive %Phoenix.Socket.Broadcast{topic: ^topic, event: "disconnect"}
      refute_received %Phoenix.Socket.Broadcast{event: "disconnect"}
    end

    test "5 wrong current passwords pause the form, not the sign-in", %{user: user} do
      new = "another good one"
      attrs = %{"password" => new, "password_confirmation" => new}
      change = &Accounts.change_own_password(user, &1, attrs)

      for _ <- 1..4, do: assert({:error, :wrong_password} = change.("wrong"))
      assert {:error, {:locked, _}} = change.("wrong")
      assert {:error, {:locked, _}} = change.(valid_password())

      assert {:ok, _} = Accounts.authenticate("ravi", valid_password())
      assert {:error, {:locked, _}} = change.(valid_password())
    end

    test "an Admin who was just switched off cannot switch off the other one", %{admin: admin} do
      other = admin_fixture()
      assert {:ok, _} = Accounts.set_active(other, admin.id, false)

      # `admin` is what their screen still holds: an active Admin.
      assert admin.active
      assert {:error, :forbidden} = Accounts.set_active(admin, other.id, false)
      assert Accounts.active_admin_count() == 1
      assert Repo.get!(User, other.id).active
    end
  end

  describe "profile" do
    setup do
      %{user: user_fixture(%{"username" => unique_username("asha")})}
    end

    test "names and bio are optional, trimmed, and checked", %{user: user} do
      ok =
        User.profile_changeset(user, %{
          "first_name" => "  Asha ",
          "last_name" => " ",
          "bio" => "hi  "
        })

      assert ok.valid?
      assert Ecto.Changeset.get_change(ok, :first_name) == "Asha"
      assert Ecto.Changeset.get_field(ok, :last_name) == nil
      assert Ecto.Changeset.get_change(ok, :bio) == "hi"

      bad =
        User.profile_changeset(user, %{
          "bio" => String.duplicate("a", 501),
          "first_name" => String.duplicate("a", 61),
          "display_as" => "nickname"
        })

      errors = errors_on(bad)
      assert errors.bio != []
      assert errors.first_name != []
      assert errors.display_as != []

      assert %{first_name: [_]} =
               errors_on(User.profile_changeset(user, %{"display_as" => "first"}))
    end

    test "display_name follows the choice", %{user: user} do
      assert Accounts.display_name(user) == user.username

      {:ok, user} =
        Accounts.update_profile(user, %{
          first_name: "Asha",
          last_name: "Raman",
          display_as: "first"
        })

      assert Accounts.display_name(user) == "Asha"
      assert Accounts.display_name(%{user | display_as: "full"}) == "Asha Raman"
    end

    test "update_profile logs the old and new values, and nothing when unchanged",
         %{user: user} do
      {:ok, user} = Accounts.update_profile(user, %{"bio" => "Keeps the minutes."})

      assert %{details: %{"bio" => %{"old" => nil, "new" => "Keeps the minutes."}}} =
               Repo.get_by!(Entry, user_id: user.id, action: "profile_update")

      assert {:ok, _} = Accounts.update_profile(user, %{"bio" => "Keeps the minutes."})

      assert Repo.aggregate(
               from(e in Entry, where: e.user_id == ^user.id and e.action == "profile_update"),
               :count
             ) == 1

      assert {:error, %Ecto.Changeset{}} =
               Accounts.update_profile(user, %{"bio" => String.duplicate("a", 501)})

      # Fields that are not part of the profile are ignored.
      assert {:ok, same} = Accounts.update_profile(user, %{"email" => "a@b.c", "role" => "admin"})
      assert same.role == user.role
    end

    test "a photo must be a PNG, JPEG or WebP of at most 2 MB", %{user: user} do
      gif = "GIF89a" <> :binary.copy(<<0>>, 20)
      big = png() <> :binary.copy(<<0>>, Accounts.photo_max_bytes())

      assert {:error, "The file is empty."} = Accounts.put_photo(user, "")
      assert {:error, "Only PNG" <> _} = Accounts.put_photo(user, gif)
      assert {:error, "Only PNG" <> _} = Accounts.put_photo(user, "hello")
      assert {:error, "The photo is larger than 2 MB" <> _} = Accounts.put_photo(user, big)
      assert Repo.get(User, user.id).photo_updated_at == nil
    end

    test "a photo is stored, replaced, read and removed", %{user: user} do
      other = user_fixture()

      assert {:ok, %{photo_updated_at: %DateTime{}} = user} = Accounts.put_photo(user, png())
      assert {:ok, _} = Accounts.put_photo(user, png())
      assert Repo.aggregate(Notepad.Accounts.Photo, :count) == 1

      assert {:ok, %{content_type: "image/png"}} = Accounts.get_photo(other, user.id)
      assert {:error, :not_found} = Accounts.get_photo(other, other.id)
      assert {:error, :not_found} = Accounts.get_photo(other, "nope")

      assert {:ok, %{photo_updated_at: nil}} = Accounts.delete_photo(user)
      assert {:error, :not_found} = Accounts.get_photo(other, user.id)

      assert ["added", "added", "removed"] =
               from(e in Entry,
                 where: e.user_id == ^user.id and e.action == "photo_change",
                 order_by: e.id,
                 select: e.details["photo"]
               )
               |> Repo.all()
    end
  end

  defp png do
    Base.decode64!(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    )
  end
end
