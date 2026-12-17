defmodule NotepadWeb.AccountLiveTest do
  use NotepadWeb.ConnCase

  import Phoenix.LiveViewTest
  alias Notepad.{Accounts, Repo}
  alias Notepad.Accounts.Session

  setup :signed_in_user

  test "opens on the password tab under the profile strip", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/account")

    assert has_element?(view, "#account-header")
    assert has_element?(view, "#account-tab-password[aria-selected='true']")
    assert has_element?(view, "#password-panel #password-form")
    refute has_element?(view, "#sign-ins")
    # All three password boxes can be shown.
    assert view |> render() |> then(&Regex.scan(~r/data-reveal/, &1)) |> length() == 3
  end

  test "each tab shows its own section and lives in the URL", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/account?tab=sign-ins")
    assert has_element?(view, "#account-tab-sign-ins[aria-selected='true']")
    assert has_element?(view, "#sign-ins")
    refute has_element?(view, "#password-form")

    {:ok, view, _html} = live(conn, ~p"/account?tab=appearance")
    assert has_element?(view, "#appearance #appearance-light")

    {:ok, view, _html} = live(conn, ~p"/account?tab=about")
    assert has_element?(view, "#about-version")
    assert has_element?(view, "#about-terms[href='/terms']")
    assert has_element?(view, "#about-privacy[href='/privacy']")
  end

  test "switching tabs patches the page; an unknown tab falls back to password", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/account?tab=bogus")
    assert has_element?(view, "#account-tab-password[aria-selected='true']")

    view |> element("#account-tab-about") |> render_click()
    assert_patch(view, ~p"/account?tab=about")
    assert has_element?(view, "#about")

    view |> element("#account-tab-password") |> render_click()
    assert_patch(view, ~p"/account")
    assert has_element?(view, "#password-form")
  end

  test "sign out asks first, from a dialog in the sidebar (FR-04)", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/account")

    assert has_element?(view, "button#sign-out")
    refute has_element?(view, "a#sign-out")
    assert has_element?(view, "#sign-out-modal.hidden #sign-out-dialog")
    assert has_element?(view, "#sign-out-confirm[href='/logout'][data-method='delete']")
    assert has_element?(view, "#sign-out-cancel")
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
