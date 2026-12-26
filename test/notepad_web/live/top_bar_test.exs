defmodule NotepadWeb.TopBarTest do
  @moduledoc "The bar at the top of every signed-in page: tabs, page buttons and the account menu."
  use NotepadWeb.ConnCase

  import Phoenix.LiveViewTest

  @admin_tabs ["#nav-users", "#nav-activity", "#nav-backup"]

  describe "as a User" do
    setup :signed_in_user

    test "there is one tab for the notes and none for the Admin pages", %{conn: conn} do
      for path <- [~p"/", ~p"/account"] do
        {:ok, view, _html} = live(conn, path)

        assert has_element?(view, "#main-nav #nav-notes[href='/']", "My notes")
        for tab <- @admin_tabs, do: refute(has_element?(view, tab))
        assert has_element?(view, "#account-menu", "User")
      end
    end

    test "Account and Sign out are in the account menu on every page (FR-04)", %{conn: conn} do
      for path <- [~p"/", ~p"/notes/new", ~p"/account"] do
        {:ok, view, _html} = live(conn, path)
        assert_account_menu(view)
      end
    end

    test "Account marks its place in the menu, and no tab", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/account")

      assert has_element?(view, "#account-menu #nav-account[aria-current=page]")
      refute has_element?(view, "#main-nav [aria-current=page]")
    end

    test "Import and Export sit in one group that small windows fold into More", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#topbar #more-menu-toggle[aria-expanded=false]")
      assert has_element?(view, "#topbar #more-menu #import-toggle")
      assert has_element?(view, "#topbar #more-menu #export-toggle")

      {:ok, view, _html} = live(conn, ~p"/account")
      refute has_element?(view, "#more-menu-toggle")
      refute has_element?(view, "#new-note")
    end

    test "with no note open, New note is only in the bar", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#topbar #new-note[href='/notes/new']")
      assert has_element?(view, "#editor-empty")
      refute has_element?(view, "#editor-empty a")
      refute has_element?(view, "#editor-empty button")
    end
  end

  describe "as an Admin" do
    setup :signed_in_admin

    test "there is a tab for each page, and only the open one is marked", %{conn: conn} do
      tabs = [
        {~p"/", "#nav-notes"},
        {~p"/admin/users", "#nav-users"},
        {~p"/admin/activity", "#nav-activity"},
        {~p"/admin/backup", "#nav-backup"}
      ]

      for {path, open} <- tabs do
        {:ok, view, _html} = live(conn, path)

        for {href, tab} <- tabs do
          assert has_element?(view, "#main-nav #{tab}[href='#{href}']")
          assert has_element?(view, "#{tab}[aria-current=page]") == (tab == open)
        end

        assert_account_menu(view)
        assert has_element?(view, "#account-menu", "Admin")
      end
    end

    test "the button beside the tabs belongs to the open page", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/users")

      assert has_element?(view, "#topbar .topbar-actions", "Add user")
      refute has_element?(view, "#new-note")
      refute has_element?(view, "#import-toggle")
    end
  end

  # The menu's button says what it opens; Sign out asks first, so it is a button.
  defp assert_account_menu(view) do
    assert has_element?(
             view,
             "#account-menu-toggle[aria-haspopup=menu][aria-expanded=false][aria-controls=account-menu]"
           )

    assert has_element?(view, "#account-menu [role=menu] a#nav-account[href='/account']")
    assert has_element?(view, "#account-menu [role=menu] button#sign-out")
    assert has_element?(view, "#sign-out-modal.hidden #sign-out-dialog")
  end
end
