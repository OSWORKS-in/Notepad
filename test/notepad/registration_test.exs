defmodule Notepad.RegistrationTest do
  @moduledoc "Change request B and C: registration and recovery keys, against a fake service."
  use Notepad.DataCase

  doctest Notepad.Registration, only: [mask: 1]

  alias Notepad.{Accounts, Registration, RegistrationStub, Repo}
  alias Notepad.Accounts.{Session, User}
  alias Notepad.Audit.Entry
  alias Notepad.Registration.{Key, Record}

  @form %{"email" => " Owner@Example.COM ", "business_name" => "Ravi Stores", "consent" => "true"}

  setup do
    %{
      service: RegistrationStub.start(),
      admin: admin_fixture(%{"username" => "boss"}),
      user: user_fixture(username: "ravi")
    }
  end

  defp log(action), do: Repo.all(from(e in Entry, where: e.action == ^action, order_by: e.id))

  defp register(admin) do
    {:ok, _} = Registration.start(admin, @form)
    {:ok, record, nil} = Registration.verify(admin, RegistrationStub.code())
    record
  end

  defp no_entry_contains?(text) do
    Repo.all(Entry) |> Enum.all?(&(not (inspect(&1.details) =~ text)))
  end

  describe "registering (CR-B1 to B4)" do
    test "a code, then the key emailed and only its hash kept", %{service: service, admin: admin} do
      assert {:ok, %Record{status: "pending", email: "owner@example.com"}} =
               Registration.start(admin, @form)

      refute Registration.registered?()
      assert [{"POST", "/api/v1/registrations", body}] = RegistrationStub.calls(service)
      assert %{"email" => "owner@example.com", "business_name" => "Ravi Stores"} = body
      assert body["app"] == "notepad" and body["install_id"] == Registration.install_id()

      assert {:ok, %Record{status: "verified"}, nil} =
               Registration.verify(admin, "123 456")

      assert Registration.registered?()
      assert [key] = RegistrationStub.keys(service)
      record = Repo.one!(Record)
      assert record.key_hash == Key.hash(key)
      assert record.outbox_key == nil
      assert record.user_id == admin.id
      assert Registration.masked_email() == "ow•••@e•••.com"

      assert [%Entry{details: %{"email" => "ow•••@e•••.com"}}] = log("registration_completed")
      assert no_entry_contains?(String.replace(key, "-", ""))
      assert no_entry_contains?(key)
    end

    test "the form needs an email and consent", %{admin: admin} do
      assert {:error, cs} = Registration.start(admin, %{"email" => "nope", "consent" => "false"})
      assert %{email: [_], consent: [_]} = errors_on(cs)
      assert {:error, cs} = Registration.start(admin, %{"consent" => "true"})
      assert %{email: ["enter your email address"]} = errors_on(cs)
    end

    test "only an Admin registers", %{user: user} do
      assert {:error, :forbidden} = Registration.start(user, @form)
      assert {:error, :forbidden} = Registration.verify(user, "123456")
      assert Repo.aggregate(Record, :count) == 0
    end

    test "offline, nothing is saved (CR-B7)", %{service: service, admin: admin} do
      RegistrationStub.set(service, :offline, true)
      assert {:error, :offline} = Registration.start(admin, @form)
      assert Repo.aggregate(Record, :count) == 0
    end

    test "wrong codes count down, then the code expires", %{admin: admin} do
      {:ok, _} = Registration.start(admin, @form)
      assert {:error, {:wrong_code, 4}} = Registration.verify(admin, "000000")
      for _ <- 1..3, do: Registration.verify(admin, "000000")
      assert {:error, :code_expired} = Registration.verify(admin, "000000")
      assert {:error, :code_expired} = Registration.verify(admin, RegistrationStub.code())
      refute Registration.registered?()
    end

    test "a registered install cannot start again", %{admin: admin} do
      register(admin)
      assert {:error, :already_registered} = Registration.start(admin, @form)
    end
  end

  describe "the key's outbox (CR-C4)" do
    test "a key that cannot be sent is held, shown once, and sent later", %{
      service: service,
      admin: admin
    } do
      RegistrationStub.set(service, :key_offline, true)
      {:ok, _} = Registration.start(admin, @form)
      assert {:ok, _, key} = Registration.verify(admin, RegistrationStub.code())
      assert key =~ ~r/^\w{4}(-\w{4}){4}$/
      assert Registration.outbox?()

      assert {:error, :offline} = Registration.flush_outbox()
      assert Registration.outbox?()

      RegistrationStub.set(service, :key_offline, false)
      assert :sent = Registration.flush_outbox()
      refute Registration.outbox?()
      assert RegistrationStub.keys(service) == [key]
      assert Repo.one!(Record).key_hash == Key.hash(key)
      assert :nothing = Registration.flush_outbox()
    end

    test "a held key is kept encrypted", %{service: service, admin: admin} do
      RegistrationStub.set(service, :key_offline, true)
      {:ok, _} = Registration.start(admin, @form)
      assert {:ok, _, key} = Registration.verify(admin, RegistrationStub.code())

      kept = Repo.one!(Record).outbox_key
      refute kept =~ key
      refute String.replace(kept, "-", "") =~ String.replace(key, "-", "")
      assert Key.unseal(kept) == {:ok, key}
    end

    test "a key held by an earlier version is still sent", %{service: service, admin: admin} do
      register(admin)
      Repo.update_all(Record, set: [outbox_key: "RK7Q-M2XD-94PZ-TWEN-8HJC"])

      assert :sent = Registration.flush_outbox()
      assert "RK7Q-M2XD-94PZ-TWEN-8HJC" in RegistrationStub.keys(service)
      refute Registration.outbox?()
    end

    test "a held key that cannot be read any more is dropped", %{service: service, admin: admin} do
      register(admin)
      sent = RegistrationStub.keys(service)
      other = Plug.Crypto.encrypt(String.duplicate("x", 64), "other", "RK7Q-M2XD-94PZ-TWEN-8HJC")
      Repo.update_all(Record, set: [outbox_key: "sealed:" <> other])

      log = ExUnit.CaptureLog.capture_log(fn -> assert :nothing = Registration.flush_outbox() end)
      assert log =~ "could not be read"
      refute Registration.outbox?()
      assert RegistrationStub.keys(service) == sent

      assert {:ok, nil} = Registration.send_new_key(admin)
      assert length(RegistrationStub.keys(service)) == length(sent) + 1
    end

    test "a held key is dropped once the service has no registration for it", %{
      service: service,
      admin: admin
    } do
      RegistrationStub.set(service, :key_offline, true)
      {:ok, _} = Registration.start(admin, @form)
      assert {:ok, _, _key} = Registration.verify(admin, RegistrationStub.code())

      RegistrationStub.set(service, :key_offline, false)
      RegistrationStub.support_delete(service)
      assert {:error, :bad_token} = Registration.flush_outbox()
      refute Registration.outbox?()
      assert RegistrationStub.keys(service) == []
    end
  end

  describe "a slow key email (CR-C4)" do
    setup %{service: service, admin: admin} do
      register(admin)
      RegistrationStub.set(service, :key_held_by, self())
      Application.put_env(:notepad, :registration_key_wait, 20)
      on_exit(fn -> Application.delete_env(:notepad, :registration_key_wait) end)
      %{first: RegistrationStub.keys(service)}
    end

    test "the key is shown, and the same send goes on: one email", %{
      service: service,
      admin: admin,
      first: first
    } do
      assert {:ok, key} = Registration.send_new_key(admin)
      assert key =~ ~r/^\w{4}(-\w{4}){4}$/
      assert_receive {:key_email, email}, 5_000
      assert Registration.outbox?()

      # A sign-in or the 5-minute retry meanwhile waits, and sends nothing.
      retry = Task.async(&Registration.flush_outbox/0)
      refute_receive {:key_email, _}, 200
      RegistrationStub.release(email)

      assert Task.await(retry, 30_000) == :nothing
      refute Registration.outbox?()
      assert RegistrationStub.keys(service) == first ++ [key]
      refute_received {:key_email, _}
    end

    test "a key made meanwhile is sent after it, and only once", %{
      service: service,
      admin: admin,
      first: first
    } do
      assert {:ok, key} = Registration.send_new_key(admin)
      assert_receive {:key_email, email}, 5_000
      assert {:ok, newer} = Registration.send_new_key(admin)
      refute newer == key

      RegistrationStub.release(email)
      assert_receive {:key_email, email}, 30_000
      assert Registration.outbox?()
      RegistrationStub.release(email)

      assert :nothing = Registration.flush_outbox()
      assert RegistrationStub.keys(service) == first ++ [key, newer]
      assert {:ok, _} = Registration.check_key(newer)
    end

    test "a slow email that fails in the end is tried again", %{
      service: service,
      admin: admin,
      first: first
    } do
      assert {:ok, key} = Registration.send_new_key(admin)
      assert_receive {:key_email, {pid, _}}, 5_000
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, :killed}, 5_000
      assert Registration.outbox?()

      RegistrationStub.set(service, :key_held_by, nil)
      assert :sent = Registration.flush_outbox()
      assert RegistrationStub.keys(service) == first ++ [key]
    end
  end

  describe "changing the email and unregistering (CR-B6)" do
    test "a new email gets a code, then a new key; the old key stops working", %{
      service: service,
      admin: admin
    } do
      register(admin)
      [old_key] = RegistrationStub.keys(service)

      assert {:ok, %Record{pending_email: "new@example.com"}} =
               Registration.change_email(admin, %{"email" => "new@example.com"})

      assert {:ok, %Record{email: "new@example.com", pending_email: nil}, nil} =
               Registration.verify(admin, RegistrationStub.code())

      assert [^old_key, new_key] = RegistrationStub.keys(service)
      assert {:error, :invalid} = Registration.check_key(old_key)
      assert {:ok, %User{id: id}} = Registration.check_key(new_key)
      assert id == admin.id

      assert [%Entry{details: %{"email" => %{"old" => "ow•••@e•••.com"}}}] =
               log("registration_email_changed")
    end

    test "a new key on request: emailed, the old one stops working, logged", %{
      service: service,
      admin: admin
    } do
      register(admin)
      [old_key] = RegistrationStub.keys(service)

      assert {:ok, nil} = Registration.send_new_key(admin)

      assert [^old_key, new_key] = RegistrationStub.keys(service)
      assert {:error, :invalid} = Registration.check_key(old_key)
      assert {:ok, %User{id: id}} = Registration.check_key(new_key)
      assert id == admin.id
      refute Registration.outbox?()
      assert [%Entry{user_id: ^id}] = log("recovery_key_sent")
      assert no_entry_contains?(new_key)
    end

    test "a new key that cannot be emailed is held and returned once", %{
      service: service,
      admin: admin
    } do
      register(admin)
      RegistrationStub.set(service, :key_offline, true)

      assert {:ok, key} = Registration.send_new_key(admin)
      assert key =~ ~r/^\w{4}(-\w{4}){4}$/
      assert Registration.outbox?()
      assert {:ok, %User{}} = Registration.check_key(key)
    end

    test "only the Admin the key recovers can ask for a new one", %{admin: admin, user: user} do
      register(admin)
      other = admin_fixture(%{"username" => "second"})

      assert {:error, :forbidden} = Registration.send_new_key(other)
      assert {:error, :forbidden} = Registration.send_new_key(user)
      assert log("recovery_key_sent") == []
    end

    test "not registered: no new key", %{admin: admin} do
      assert {:error, :forbidden} = Registration.send_new_key(admin)
    end

    test "cancelling a change keeps the registration", %{admin: admin} do
      register(admin)
      {:ok, _} = Registration.change_email(admin, %{"email" => "new@example.com"})
      assert :ok = Registration.cancel_pending(admin)
      assert %Record{email: "owner@example.com", pending_email: nil} = Repo.one!(Record)
    end

    test "unregistering deletes it on the service and here", %{service: service, admin: admin} do
      register(admin)
      [key] = RegistrationStub.keys(service)

      RegistrationStub.set(service, :offline, true)
      assert {:error, :offline} = Registration.unregister(admin)
      assert Registration.registered?()

      RegistrationStub.set(service, :offline, false)
      assert :ok = Registration.unregister(admin)
      refute Registration.registered?()
      refute RegistrationStub.get(service, :registered)
      assert {:error, :not_registered} = Registration.check_key(key)
      assert [_] = log("registration_removed")
    end

    test "unregistering after support deleted it on the service still works", %{
      service: service,
      admin: admin
    } do
      register(admin)
      RegistrationStub.support_delete(service)

      assert :ok = Registration.unregister(admin)
      refute Registration.registered?()
      assert [_] = log("registration_removed")
    end
  end

  describe "recovery (CR-C3 to C6)" do
    setup %{service: service, admin: admin} do
      register(admin)
      [key] = RegistrationStub.keys(service)
      %{key: key}
    end

    test "the key lets the Admin set a new password, then works no more", %{
      service: service,
      admin: admin,
      key: key
    } do
      _token = Accounts.create_session(admin)
      assert {:ok, %User{id: id} = found} = Registration.check_key(String.downcase(key))
      assert id == admin.id

      assert {:ok, %User{}, nil} =
               Registration.finish_recovery(found, %{
                 "password" => "brand new pass 7",
                 "password_confirmation" => "brand new pass 7"
               })

      assert {:ok, _} = Accounts.authenticate("boss", "brand new pass 7")
      assert Repo.aggregate(from(s in Session, where: s.user_id == ^admin.id), :count) == 0
      assert {:error, :invalid} = Registration.check_key(key)

      assert [^key, new_key] = RegistrationStub.keys(service)
      assert {:ok, _} = Registration.check_key(new_key)
      assert [_] = log("recovery_key_used")
      assert no_entry_contains?(String.replace(new_key, "-", ""))
    end

    test "a switched-off Admin is switched back on (CR-C6)", %{admin: admin, key: key} do
      admin |> Ecto.Changeset.change(active: false) |> Repo.update!()
      {:ok, found} = Registration.check_key(key)

      {:ok, user, nil} =
        Registration.finish_recovery(found, %{"password" => "brand new pass 7"})

      assert user.active
      assert [%Entry{details: %{"reactivated" => true}}] = log("recovery_key_used")
    end

    test "a weak password is refused and nothing changes", %{admin: admin, key: key} do
      {:ok, found} = Registration.check_key(key)

      assert {:error, %Ecto.Changeset{}} =
               Registration.finish_recovery(found, %{"password" => "x"})

      assert {:ok, _} = Registration.check_key(key)
      assert Repo.get!(User, admin.id).hashed_password == admin.hashed_password
    end

    test "5 wrong keys lock recovery for 15 minutes, each try logged (CR-C5)", %{key: key} do
      for _ <- 1..4, do: assert({:error, :invalid} = Registration.check_key(Key.generate()))
      assert {:error, {:locked, until}} = Registration.check_key("not a key")
      assert DateTime.diff(until, DateTime.utc_now()) in 890..900
      assert {:error, {:locked, _}} = Registration.check_key(key)
      assert length(log("recovery_key_failed")) == 6
    end

    test "recovery locks apart from passwords", %{key: key} do
      for _ <- 1..5, do: Accounts.authenticate("boss", "wrong password 1")
      assert {:ok, _} = Registration.check_key(key)
    end

    test "a new key that cannot be sent is held and returned once", %{
      service: service,
      key: key
    } do
      RegistrationStub.set(service, :key_offline, true)
      {:ok, found} = Registration.check_key(key)

      assert {:ok, _, held} =
               Registration.finish_recovery(found, %{"password" => "brand new pass 7"})

      assert is_binary(held) and held != key
      assert Registration.outbox?()
      assert {:ok, _} = Registration.check_key(held)
    end
  end

  test "not registered: the key path is closed" do
    assert {:error, :not_registered} = Registration.check_key(Key.generate())
    assert Registration.masked_email() == nil
  end

  describe "reminder (CR-B5)" do
    test "Admins of an unregistered install see it until they hide it", %{
      admin: admin,
      user: user
    } do
      assert Registration.reminder?(admin)
      refute Registration.reminder?(user)
      Registration.hide_reminder(admin)
      refute Registration.reminder?(admin)
      assert Registration.reminder?(admin_fixture())
    end

    test "nobody sees it once registered", %{admin: admin} do
      register(admin)
      refute Registration.reminder?(admin)
    end
  end

  test "install_id is made once" do
    id = Registration.install_id()
    assert {:ok, _} = Ecto.UUID.cast(id)
    assert Registration.install_id() == id
  end
end
