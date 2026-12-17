defmodule NotepadWeb.AccountLiveTest do
  use NotepadWeb.ConnCase

  import Phoenix.LiveViewTest
  alias Notepad.{Accounts, Repo}
  alias Notepad.Accounts.Session

  setup :signed_in_user

  test "shows the profile, security, sign-ins, appearance and about sections", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/account")

    for id <- ~w(account-header password-panel sign-ins appearance about) do
      assert has_element?(view, "##{id}")
    end

    assert has_element?(view, "#about-terms[href='/terms']")
    assert has_element?(view, "#about-privacy[href='/privacy']")
    # All three password boxes can be shown.
    assert has_element?(view, "#password-form [data-reveal]")
    assert view |> render() |> then(&Regex.scan(~r/data-reveal/, &1)) |> length() == 3
  end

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
