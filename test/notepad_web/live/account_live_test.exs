defmodule NotepadWeb.AccountLiveTest do
  use NotepadWeb.ConnCase

  import Phoenix.LiveViewTest
  alias Notepad.{Accounts, Repo}
  alias Notepad.Accounts.Session

  setup :signed_in_user

  test "opens on Profile: a menu at the left, the photo, who you are and the form", %{
    conn: conn,
    user: user
  } do
    {:ok, view, _html} = live(conn, ~p"/account")

    assert has_element?(view, ".acct-nav #account-tab-profile[aria-selected='true']")
    assert has_element?(view, ".acct-nav #account-tab-password")
    assert has_element?(view, ".acct-nav #account-tab-sign-ins")
    refute has_element?(view, "#account-tab-registration")

    assert has_element?(view, "#profile-panel #account-header #account-name")
    assert has_element?(view, "#account-username", user.username)
    assert has_element?(view, "#account-role", "User")
    assert has_element?(view, "#profile-panel #profile-form")
    refute has_element?(view, "#password-form")

    # No photo: the person icon on the user's own colour, and a menu to add one.
    assert has_element?(view, "span#account-avatar[class*='avatar-c'] .hero-user-solid")
    assert has_element?(view, "#account-photo-menu #photo-form #photo-upload")
    refute has_element?(view, "#photo-remove")

    # Nothing changed yet, so there is nothing to save.
    assert has_element?(view, "#profile-save[disabled]")
    view |> form("#profile-form", user: %{first_name: "Asha"}) |> render_change()
    refute has_element?(view, "#profile-save[disabled]")

    refute has_element?(view, "#user_email")
    refute has_element?(view, "#user_phone")
    refute has_element?(view, "#sign-ins")
  end

  test "Change password is its own section", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/account?tab=password")

    assert has_element?(view, "#account-tab-password[aria-selected='true']")
    assert has_element?(view, "#password-panel #password-form")
    refute has_element?(view, "#profile-form")
    # All three password boxes can be shown.
    assert view |> render() |> then(&Regex.scan(~r/data-reveal/, &1)) |> length() == 3
  end

  test "each sign-in names the desktop system; older ones show a dash", %{conn: conn, user: user} do
    ids =
      for os <- ["windows", "linux", "macos", nil] do
        Notepad.Repo.insert!(%Notepad.Audit.Entry{
          action: "sign_in",
          user_id: user.id,
          username: user.username,
          os: os
        }).id
      end

    {:ok, view, _html} = live(conn, ~p"/account?tab=sign-ins")

    for {id, name} <- Enum.zip(ids, ["Windows", "Linux", "macOS", "–"]),
        do: assert(has_element?(view, "#sign-in-#{id} .desktop-os", name))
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
    assert has_element?(view, "#about-maker", "osworks.in")
    assert has_element?(view, "#about-terms[href='/terms']")
    assert has_element?(view, "#about-privacy[href='/privacy']")

    # The version and the legal links live here, not at the foot of the sidebar.
    refute has_element?(view, "#nav-terms")
    refute has_element?(view, "#nav-privacy")
  end

  test "switching tabs patches the page; an unknown tab falls back to Profile", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/account?tab=bogus")
    assert has_element?(view, "#account-tab-profile[aria-selected='true']")

    {:ok, view, _html} = live(conn, ~p"/account?tab=password")
    assert has_element?(view, "#password-form")

    view |> element("#account-tab-about") |> render_click()
    assert_patch(view, ~p"/account?tab=about")
    assert has_element?(view, "#about")

    view |> element("#account-tab-profile") |> render_click()
    assert_patch(view, ~p"/account")
    assert has_element?(view, "#profile-form")
  end

  test "saves the profile and shows the chosen name", %{conn: conn, user: user} do
    {:ok, view, _html} = live(conn, ~p"/account")

    view
    |> form("#profile-form",
      user: %{
        first_name: " Asha ",
        last_name: "Raman",
        display_as: "full",
        bio: "Writes the meeting notes."
      }
    )
    |> render_submit()

    saved = Repo.get!(Accounts.User, user.id)
    assert saved.first_name == "Asha"
    assert saved.last_name == "Raman"
    assert saved.display_as == "full"
    assert saved.bio == "Writes the meeting notes."

    assert has_element?(view, "#account-name", "Asha Raman")
    assert has_element?(view, "#account-username", user.username)
    assert has_element?(view, "#nav-account-name", "Asha Raman")
    assert has_element?(view, "#bio-count", "25 / 500")

    assert %{details: %{"first_name" => %{"old" => nil, "new" => "Asha"}}} =
             Repo.get_by!(Notepad.Audit.Entry, user_id: user.id, action: "profile_update")
  end

  test "bad profile values are shown on the form and not saved", %{conn: conn, user: user} do
    {:ok, view, _html} = live(conn, ~p"/account")

    view
    |> form("#profile-form",
      user: %{bio: String.duplicate("a", 501), display_as: "first", first_name: ""}
    )
    |> render_change()

    assert has_element?(view, "#profile-form .field-error")

    view
    |> form("#profile-form",
      user: %{bio: String.duplicate("a", 501), display_as: "first", first_name: ""}
    )
    |> render_submit()

    saved = Repo.get!(Accounts.User, user.id)
    assert saved.bio == nil
    assert saved.display_as == "username"
  end

  test "a photo can be uploaded, shown and removed", %{conn: conn, user: user} do
    {:ok, view, _html} = live(conn, ~p"/account")

    photo =
      file_input(view, "#photo-form", :photo, [
        %{name: "me.png", content: png_bytes(), type: "image/png"}
      ])

    render_upload(photo, "me.png")

    assert has_element?(view, "img#account-avatar.avatar-photo")
    assert has_element?(view, "#photo-remove")
    assert %{photo_updated_at: %DateTime{}} = Repo.get!(Accounts.User, user.id)

    view |> element("#photo-remove") |> render_click()
    assert has_element?(view, "#photo-remove-dialog")
    view |> element("#photo-remove-confirm") |> render_click()

    refute has_element?(view, "img#account-avatar")
    assert has_element?(view, "span#account-avatar .hero-user-solid")
    assert %{photo_updated_at: nil} = Repo.get!(Accounts.User, user.id)
  end

  test "the sidebar photo loads at once and is loaded again if it breaks", %{
    conn: conn,
    user: user
  } do
    {:ok, _} = Accounts.put_photo(user, png_bytes())

    for path <- [~p"/", ~p"/account"] do
      {:ok, view, _html} = live(conn, path)
      assert has_element?(view, ~s(img#nav-account-avatar[loading="eager"][phx-hook]))
    end

    {:ok, view, _html} = live(conn, ~p"/account")
    assert has_element?(view, ~s(img#account-avatar[loading="eager"][phx-hook]))
  end

  test "a file that is not a picture is refused in plain words", %{conn: conn, user: user} do
    {:ok, view, _html} = live(conn, ~p"/account")

    photo =
      file_input(view, "#photo-form", :photo, [
        %{name: "me.png", content: "not really a png", type: "image/png"}
      ])

    render_upload(photo, "me.png")

    assert has_element?(view, "#photo-error", "Only PNG, JPEG and WebP")
    assert %{photo_updated_at: nil} = Repo.get!(Accounts.User, user.id)
  end

  defp png_bytes do
    # A 1×1 PNG.
    Base.decode64!(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    )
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
    {:ok, view, _html} = live(conn, ~p"/account?tab=password")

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

    # This window stays signed in.
    render_click(view, "activity", %{})
    assert has_element?(view, "#password-form")
    assert Repo.aggregate(Session, :count) == 1
  end

  test "after 5 wrong current passwords the form says when to try again", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/account?tab=password")

    params = %{
      current_password: "nope",
      password: "my new secret",
      password_confirmation: "my new secret"
    }

    for _ <- 1..5, do: view |> form("#password-form", user: params) |> render_submit()
    assert has_element?(view, "#password-form", "Try again after")
  end

  test "a wrong current password is shown on the form", %{conn: conn, user: user} do
    {:ok, view, _html} = live(conn, ~p"/account?tab=password")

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
    {:ok, view, _html} = live(conn, ~p"/account?tab=password")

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
