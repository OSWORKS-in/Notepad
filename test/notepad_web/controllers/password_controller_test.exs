defmodule NotepadWeb.PasswordControllerTest do
  @moduledoc """
  CR-A3: after signing in with a temporary password, nothing but "Choose your
  password" (and signing out) is open until a new password is chosen.
  """
  use NotepadWeb.ConnCase

  alias Notepad.{Accounts, Repo}
  alias Notepad.Accounts.User
  alias NotepadWeb.DesktopGuard

  setup %{conn: conn} do
    admin = admin_fixture()
    user = user_fixture(%{"username" => "ravi"})
    note = note_fixture(user)
    {:ok, _, temp} = Accounts.reset_password(admin, user.id)

    conn = post(conn, ~p"/login", %{"session" => %{"username" => "ravi", "password" => temp}})
    %{conn: conn, user: user, note: note, temp: temp}
  end

  test "signing in with a temporary password leads to Choose your password", %{conn: conn} do
    assert redirected_to(conn) == ~p"/choose-password"
    body = conn |> recycle() |> get(~p"/choose-password") |> html_response(200)
    assert body =~ ~s(id="choose-password-form")
    assert body =~ ~s(id="choose-password-sign-out")
  end

  test "every other page sends them back", %{conn: conn, note: note, user: user} do
    for path <- [
          ~p"/",
          ~p"/notes/new",
          ~p"/notes/#{note.id}",
          ~p"/account",
          ~p"/admin/users",
          ~p"/notes/#{note.id}/assets/1",
          ~p"/users/#{user.id}/photo"
        ] do
      conn = conn |> recycle() |> get(path)
      assert redirected_to(conn) == ~p"/choose-password", "expected a redirect for #{path}"
    end
  end

  test "a live screen will not mount either", %{conn: conn} do
    token = get_session(conn, "user_token")

    socket = %Phoenix.LiveView.Socket{
      endpoint: NotepadWeb.Endpoint,
      router: NotepadWeb.Router,
      private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}}
    }

    session = %{"user_token" => token, DesktopGuard.session_key() => DesktopGuard.boot_id()}

    assert {:halt, %{redirected: {:redirect, %{to: "/choose-password"}}}} =
             NotepadWeb.UserAuth.on_mount(:require_user, %{}, session, socket)
  end

  test "the temporary password is refused as the new one", %{conn: conn, temp: temp} do
    conn =
      conn
      |> recycle()
      |> post(~p"/choose-password", %{
        "user" => %{"password" => temp, "password_confirmation" => temp}
      })

    html = html_response(conn, 422)
    assert html =~ "different from the temporary one"
    assert Repo.get_by!(User, username: "ravi").must_change_password

    # The form shown again still posts, so the next try reaches the controller.
    form = html |> LazyHTML.from_document() |> LazyHTML.query("#choose-password-form")
    assert LazyHTML.attribute(form, "method") == ["post"]
    assert form |> LazyHTML.query("input[name=_method]") |> Enum.empty?()
  end

  test "choosing a password opens the app", %{conn: conn} do
    new = "my own password 7"

    conn =
      conn
      |> recycle()
      |> post(~p"/choose-password", %{
        "user" => %{"password" => new, "password_confirmation" => new}
      })

    assert redirected_to(conn) == ~p"/"
    refute Repo.get_by!(User, username: "ravi").must_change_password

    conn = conn |> recycle() |> get(~p"/account")
    assert html_response(conn, 200)
    assert redirected_to(conn |> recycle() |> get(~p"/choose-password")) == ~p"/"
  end

  test "is closed to others" do
    conn = build_conn()
    assert redirected_to(get(conn, ~p"/choose-password")) == ~p"/login"

    other = user_fixture()
    conn = conn |> sign_in(other) |> get(~p"/choose-password")
    assert redirected_to(conn) == ~p"/"
  end
end
