defmodule NotepadWeb.RecoveryControllerTest do
  @moduledoc """
  Change request C: Forgot password? → Use recovery key → a new password, for
  the registered Admin (CR-C3 to C6), against a fake registration service.
  """
  use NotepadWeb.ConnCase

  import Ecto.Query

  alias Notepad.{Registration, RegistrationStub, Repo}
  alias Notepad.Accounts.User
  alias Notepad.Audit.Entry

  @new_password "brand new pass 7"

  setup do
    service = RegistrationStub.start()
    admin = admin_fixture(%{"username" => "boss"})
    %{service: service, admin: admin}
  end

  defp register(%{service: service, admin: admin}) do
    {:ok, _} =
      Registration.start(admin, %{"email" => "owner@example.com", "consent" => "true"})

    {:ok, _, nil} = Registration.verify(admin, RegistrationStub.code())
    [key] = RegistrationStub.keys(service)
    %{key: key}
  end

  defp has?(conn, selector, status \\ 200) do
    conn
    |> html_response(status)
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> Enum.any?()
  end

  defp text(conn, selector, status \\ 200) do
    conn
    |> html_response(status)
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> LazyHTML.text()
  end

  defp failures,
    do: Repo.aggregate(from(e in Entry, where: e.action == "recovery_key_failed"), :count)

  describe "not registered" do
    test "Forgot keeps the support answer and /recover sends back", %{conn: conn} do
      conn = get(conn, ~p"/forgot-password")
      refute has?(conn, "#forgot-use-key")
      assert text(conn, "#forgot-admin") =~ "office@osworks.in"

      conn = conn |> recycle() |> get(~p"/recover")
      assert redirected_to(conn) == ~p"/forgot-password"
    end
  end

  describe "registered" do
    setup :register

    test "Forgot shows the masked email and the way to the key (CR-C3)", %{conn: conn} do
      conn = get(conn, ~p"/forgot-password")
      assert text(conn, "#forgot-email") == "ow•••@example.com"
      assert has?(conn, "#forgot-use-key[href='/recover']")
      refute html_response(conn, 200) =~ "owner@example.com"
    end

    test "the right key, then a new password, signs the Admin in", %{
      conn: conn,
      key: key,
      service: service
    } do
      assert has?(get(conn, ~p"/recover"), "#recovery-form")

      conn = post(conn, ~p"/recover", %{"recovery" => %{"key" => String.downcase(key)}})
      assert redirected_to(conn) == ~p"/recover/password"
      assert has?(conn |> recycle() |> get(~p"/recover/password"), "#recovery-password-form")

      conn =
        conn
        |> recycle()
        |> post(~p"/recover/password", %{
          "user" => %{"password" => @new_password, "password_confirmation" => @new_password}
        })

      assert redirected_to(conn) == ~p"/"
      assert get_session(conn, "user_token")
      refute get_session(conn, :recovery)
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "ow•••@example.com"

      # The used key is spent; a new one went out (CR-C4).
      assert [^key, _new] = RegistrationStub.keys(service)
      assert {:error, :invalid} = Registration.check_key(key)
    end

    test "a switched-off Admin is back on after recovery (CR-C6)", %{
      conn: conn,
      key: key,
      admin: admin
    } do
      admin |> Ecto.Changeset.change(active: false) |> Repo.update!()
      conn = post(conn, ~p"/recover", %{"recovery" => %{"key" => key}})

      conn =
        conn
        |> recycle()
        |> post(~p"/recover/password", %{"user" => %{"password" => @new_password}})

      assert redirected_to(conn) == ~p"/"
      assert Repo.get!(User, admin.id).active
    end

    test "a wrong key says so; 5 lock recovery for 15 minutes (CR-C5)", %{conn: conn, key: key} do
      conn = post(conn, ~p"/recover", %{"recovery" => %{"key" => "AAAA-AAAA-AAAA-AAAA-AAAA"}})
      assert text(conn, "#recovery-error", 422) =~ "not right"

      for _ <- 1..3,
          do: post(recycle(conn), ~p"/recover", %{"recovery" => %{"key" => "wrong"}})

      conn = post(recycle(conn), ~p"/recover", %{"recovery" => %{"key" => "wrong"}})
      assert text(conn, "#recovery-error", 429) =~ "Try again in 15 minutes"

      # Even the right key waits now, and every try is in the log.
      conn = post(recycle(conn), ~p"/recover", %{"recovery" => %{"key" => key}})
      assert html_response(conn, 429)
      assert failures() == 6
    end

    test "the password page is closed without a right key", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/recover/password")) == ~p"/recover"

      conn = post(conn, ~p"/recover/password", %{"user" => %{"password" => @new_password}})
      assert redirected_to(conn) == ~p"/recover"
      refute get_session(conn, "user_token")
    end

    test "the key's marker runs out after 10 minutes", %{conn: conn, admin: admin} do
      conn =
        init_test_session(conn, %{
          recovery: %{"user_id" => admin.id, "until" => System.system_time(:second) - 1}
        })

      assert redirected_to(get(conn, ~p"/recover/password")) == ~p"/recover"
    end

    test "a weak password is refused and the key still works", %{conn: conn, key: key} do
      conn = post(conn, ~p"/recover", %{"recovery" => %{"key" => key}})

      conn =
        conn
        |> recycle()
        |> post(~p"/recover/password", %{"user" => %{"password" => "short"}})

      assert has?(conn, "#recovery-password-form", 422)
      assert {:ok, _} = Registration.check_key(key)
    end

    test "offline, the new key is shown once after sign-in (CR-C4)", %{
      conn: conn,
      key: key,
      service: service
    } do
      RegistrationStub.set(service, :key_offline, true)
      conn = post(conn, ~p"/recover", %{"recovery" => %{"key" => key}})

      conn =
        conn
        |> recycle()
        |> post(~p"/recover/password", %{"user" => %{"password" => @new_password}})

      held = text(conn, "#recovery-key")
      assert held =~ ~r/^\w{4}(-\w{4}){4}$/
      assert has?(conn, "#recovery-key-continue[href='/']")
      assert get_session(conn, "user_token")
      assert Registration.outbox?()
      assert {:ok, _} = Registration.check_key(held)
    end
  end
end
