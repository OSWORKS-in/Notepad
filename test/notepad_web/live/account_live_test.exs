defmodule NotepadWeb.AccountLiveTest do
  use NotepadWeb.ConnCase

  import Phoenix.LiveViewTest
  alias Notepad.{Accounts, Repo}
  alias Notepad.Accounts.Session

  setup :signed_in_user

  test "changes the password with the current one", %{conn: conn, user: user} do
    {:ok, view, _html} = live(conn, ~p"/account")

    view
    |> form("#password-form",
      user: %{
        current_password: valid_password(),
        password: "my new secret",
        password_confirmation: "my new secret"
      }
    )
    |> render_submit()

    assert {:ok, _} = Accounts.authenticate(user.username, "my new secret")
  end

  test "a wrong current password is shown on the form", %{conn: conn, user: user} do
    {:ok, view, _html} = live(conn, ~p"/account")

    view
    |> form("#password-form",
      user: %{
        current_password: "nope",
        password: "my new secret",
        password_confirmation: "my new secret"
      }
    )
    |> render_submit()

    assert has_element?(view, "#password-form", "is not right")
    assert {:ok, _} = Accounts.authenticate(user.username, valid_password())
  end

  test "an expired session is signed out on the next click (FR-04)", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/account")

    Repo.update_all(Session,
      set: [last_seen_at: DateTime.add(DateTime.utc_now(), -16 * 60, :second)]
    )

    view |> form("#password-form", user: %{current_password: "x"}) |> render_change()
    assert_redirect(view, ~p"/login")
  end

  test "the idle timer check signs out after 15 minutes even without clicks", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/account")

    Repo.update_all(Session,
      set: [last_seen_at: DateTime.add(DateTime.utc_now(), -16 * 60, :second)]
    )

    send(view.pid, :session_check)
    assert_redirect(view, ~p"/login")
  end
end
