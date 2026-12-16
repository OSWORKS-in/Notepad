defmodule NotepadWeb.AdminLiveTest do
  use NotepadWeb.ConnCase, async: false
  @moduletag :capture_log

  import Phoenix.LiveViewTest
  alias Notepad.{Accounts, Backup, Repo}
  alias Notepad.Accounts.User
  alias Notepad.Notes.Note

  setup :signed_in_admin

  describe "users (FR-05)" do
    test "adds a user", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/users")
      view |> element("#add-user") |> render_click()

      view
      |> form("#new-user-form", user: %{username: "x", password: "short"})
      |> render_change()

      assert has_element?(view, "#new-user-form", "at least 8 characters")

      view
      |> form("#new-user-form",
        user: %{
          username: "priya",
          role: "user",
          password: valid_password(),
          password_confirmation: valid_password()
        }
      )
      |> render_submit()

      assert %User{role: :user, active: true} = user = Repo.get_by(User, username: "priya")
      assert has_element?(view, "#users-#{user.id}", "priya")
    end

    test "switches a user off after confirming, and back on", %{conn: conn} do
      user = user_fixture(username: "suresh")
      {:ok, view, _html} = live(conn, ~p"/admin/users")

      view |> element("#off-#{user.id}") |> render_click()
      view |> element("#confirm-off-#{user.id}") |> render_click()
      refute Repo.get!(User, user.id).active
      assert {:error, :inactive} = Accounts.authenticate("suresh", valid_password())

      view |> element("#on-#{user.id}") |> render_click()
      assert Repo.get!(User, user.id).active
    end

    test "the Admin has no switch-off button for themselves", %{conn: conn, admin: admin} do
      {:ok, view, _html} = live(conn, ~p"/admin/users")
      refute has_element?(view, "#off-#{admin.id}")
    end

    test "a forged switch-off of yourself is refused", %{conn: conn, admin: admin} do
      {:ok, view, _html} = live(conn, ~p"/admin/users")
      render_click(view, "deactivate", %{"id" => to_string(admin.id)})
      assert Repo.get!(User, admin.id).active
    end

    test "sets a new password", %{conn: conn} do
      user = user_fixture(username: "gopi")
      {:ok, view, _html} = live(conn, ~p"/admin/users")
      view |> element("#reset-#{user.id}") |> render_click()

      view
      |> form("#reset-form",
        user: %{password: "new password 1", password_confirmation: "new password 1"}
      )
      |> render_submit()

      assert {:ok, _} = Accounts.authenticate("gopi", "new password 1")
    end
  end

  describe "activity log (FR-13, FR-14)" do
    test "lists entries and filters by action", %{conn: conn} do
      user = user_fixture(username: "dev")
      note = note_fixture(user, title: "Logged")
      Accounts.authenticate("dev", "wrong")

      {:ok, view, _html} = live(conn, ~p"/admin/activity")
      assert has_element?(view, "#entries", "Logged")
      assert has_element?(view, "#entries", "Sign in failed")

      view |> form("#filter-form", filter: %{action: "note_create"}) |> render_change()
      assert_patch(view, ~p"/admin/activity?action=note_create")
      assert has_element?(view, "#entries", "##{note.id}")
      refute has_element?(view, "#entries", "Sign in failed")
    end

    test "shows old and new values of an edit", %{conn: conn} do
      user = user_fixture()
      note = note_fixture(user, title: "Rent", amount: "100")
      {:ok, _} = Notepad.Notes.update_note(user, note.id, %{"amount" => "150"})

      {:ok, view, _html} = live(conn, ~p"/admin/activity?action=note_update")
      assert has_element?(view, "#entries", "₹100.00")
      assert has_element?(view, "#entries", "₹150.00")
    end
  end

  describe "backup and restore (FR-15, FR-17)" do
    setup do
      File.rm_rf!(Backup.pre_restore_dir())
      %{dir: tmp_folder("live-backup")}
    end

    test "backs up to a chosen folder", %{conn: conn, dir: dir} do
      {:ok, view, _html} = live(conn, ~p"/admin/backup")
      view |> form("#backup-form", backup: %{folder: dir}) |> render_submit()
      render_async(view)

      assert has_element?(view, "#backup-done")
      assert [name] = File.ls!(dir)
      assert name =~ ~r/\.npbak$/
    end

    test "a missing folder gives a plain message", %{conn: conn, dir: dir} do
      {:ok, view, _html} = live(conn, ~p"/admin/backup")
      view |> form("#backup-form", backup: %{folder: Path.join(dir, "gone")}) |> render_submit()
      assert render_async(view) =~ "Is the USB drive plugged in?"
    end

    test "restore checks the file, asks for RESTORE, then signs everyone out", %{
      conn: conn,
      admin: admin,
      dir: dir
    } do
      note = note_fixture(admin, title: "In the backup")
      {:ok, %{path: path}} = Backup.create(admin, dir)
      Repo.delete!(note)

      {:ok, view, _html} = live(conn, ~p"/admin/backup")
      view |> form("#restore-form", restore: %{file: path}) |> render_submit()
      render_async(view)

      assert has_element?(view, "#restore-confirm", "1 note")
      assert has_element?(view, "#restore-now[disabled]")

      view |> form("#restore-confirm-form", confirm: %{word: "RESTORE"}) |> render_change()
      refute has_element?(view, "#restore-now[disabled]")

      view |> form("#restore-confirm-form", confirm: %{word: "RESTORE"}) |> render_submit()

      # The restore runs in the background, then sends the Admin to sign in.
      {path, flash} = assert_redirect(view, 5_000)
      assert path == ~p"/login"
      assert flash["info"] =~ "Restore finished."
      assert Repo.get(Note, note.id)
      assert [_pre] = Backup.list_backups(Backup.pre_restore_dir())
    end

    test "a wrong file is refused before any warning", %{conn: conn, dir: dir} do
      path = Path.join(dir, "photo.npbak")
      File.write!(path, "not a backup")

      {:ok, view, _html} = live(conn, ~p"/admin/backup")
      view |> form("#restore-form", restore: %{file: path}) |> render_submit()

      assert render_async(view) =~ "not a Notepad backup"
      refute has_element?(view, "#restore-confirm")
    end
  end
end
