defmodule NotepadWeb.AdminLiveTest do
  use NotepadWeb.ConnCase, async: false
  @moduletag :capture_log

  import Phoenix.LiveViewTest
  alias Notepad.{Accounts, Backup, Repo}
  alias Notepad.Accounts.User
  alias Notepad.Notes.Note

  setup :signed_in_admin

  # A 1x1 PNG, for the profile photo.
  @png "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="

  describe "users (FR-05)" do
    test "adds a user with a temporary password, shown once (CR-A5)", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/users")
      view |> element("#add-user") |> render_click()
      # The Admin no longer chooses the password.
      refute has_element?(view, "#new-user-form input[type=password]")

      view |> form("#new-user-form", user: %{username: "x"}) |> render_change()
      assert has_element?(view, "#new-user-form", "use 3 to 32")

      view |> form("#new-user-form", user: %{username: "priya", role: "user"}) |> render_submit()

      assert %User{role: :user, active: true, must_change_password: true} =
               user = Repo.get_by(User, username: "priya")

      assert has_element?(view, "#users-#{user.id}", "priya")
      assert has_element?(view, "#temp-tag-#{user.id}")

      temp = view |> element("#temp-password") |> render() |> LazyHTML.from_fragment()
      temp = LazyHTML.text(temp)
      assert temp =~ Notepad.Accounts.TempPassword.format()
      assert {:ok, _} = Accounts.authenticate("priya", temp)

      view |> element("#temp-password-done") |> render_click()
      refute has_element?(view, "#temp-password-panel")
      refute render(view) =~ temp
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

    test "gives a temporary password after confirming (CR-A1)", %{conn: conn} do
      user = user_fixture(username: "gopi")
      {:ok, view, _html} = live(conn, ~p"/admin/users")
      view |> element("#reset-#{user.id}") |> render_click()
      assert has_element?(view, "#reset-dialog")
      refute has_element?(view, "#reset-dialog input[type=password]")

      view |> element("#confirm-reset-#{user.id}") |> render_click()

      temp = view |> element("#temp-password") |> render() |> LazyHTML.from_fragment()
      temp = LazyHTML.text(temp)
      assert has_element?(view, "#copy-temp-password[data-copy='#{temp}']")
      assert {:error, :invalid} = Accounts.authenticate("gopi", valid_password())
      assert {:ok, _} = Accounts.authenticate("gopi", temp)
    end

    test "cancelling the reset changes nothing", %{conn: conn} do
      user = user_fixture(username: "meena")
      {:ok, view, _html} = live(conn, ~p"/admin/users")
      view |> element("#reset-#{user.id}") |> render_click()
      render_click(view, "cancel_reset")
      refute has_element?(view, "#reset-dialog")
      assert {:ok, _} = Accounts.authenticate("meena", valid_password())
    end

    test "the Admin has no Password button for themselves", %{conn: conn, admin: admin} do
      {:ok, view, _html} = live(conn, ~p"/admin/users")
      refute has_element?(view, "#reset-#{admin.id}")
    end

    test "warns while only one Admin can sign in (CR-E2)", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/users")
      assert has_element?(view, "#one-admin-warning")

      view |> element("#add-second-admin") |> render_click()
      assert has_element?(view, "#new-user-form select option[value=admin][selected]")

      view
      |> form("#new-user-form", user: %{username: "second", role: "admin"})
      |> render_submit()

      refute has_element?(view, "#one-admin-warning")
    end
  end

  describe "users page summary" do
    test "shows the Notepad logo, counts, notes per user and last sign-in", %{conn: conn} do
      anu = user_fixture(username: "anu")
      off = user_fixture(username: "kavi")
      {:ok, _} = Accounts.set_active(Repo.get_by!(User, role: :admin), off.id, false)
      note_fixture(anu)
      {:ok, _} = Accounts.authenticate("anu", valid_password())

      {:ok, view, _html} = live(conn, ~p"/admin/users")
      assert has_element?(view, "#brand svg#brand-logo")
      assert has_element?(view, "#stat-admins", "1")
      assert has_element?(view, "#stat-users", "1")
      assert has_element?(view, "#stat-off.stat-tile-warn", "1")
      assert has_element?(view, "#users-#{anu.id} td", "Today")
      assert has_element?(view, "#users-#{off.id} td", "Never")
    end

    test "search narrows the list", %{conn: conn} do
      anu = user_fixture(username: "anu")
      babu = user_fixture(username: "babu")
      {:ok, view, _html} = live(conn, ~p"/admin/users")

      view |> form("#users-search-form", search: %{q: "AN"}) |> render_change()
      assert has_element?(view, "#users-#{anu.id}")
      refute has_element?(view, "#users-#{babu.id}")
      assert has_element?(view, "#users-shown", "1 of")

      view |> form("#users-search-form", search: %{q: "zzz"}) |> render_change()
      assert has_element?(view, "#users-empty")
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

    test "the filters, headings and pager sit outside the scrolling rows", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/activity")
      assert has_element?(view, "#activity-view > #filter-form")
      assert has_element?(view, "#activity-view > .dt-wrap thead")
      assert has_element?(view, "#activity-view > .dt-wrap tbody#entries")
      assert has_element?(view, "#activity-view > nav.pager")
    end

    test "rows line up at the top and empty dates look empty", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/activity")
      assert has_element?(view, "table.dt-top tbody#entries")
      assert has_element?(view, "#filter_from.input-empty")

      view |> form("#filter-form", filter: %{from: "2026-12-01"}) |> render_change()
      refute has_element?(view, "#filter_from.input-empty")
    end

    test "shows an autosave session's saves as one row with its times", %{conn: conn} do
      user = user_fixture()
      note = note_fixture(user, title: "Rent", body: "first")

      {:ok, n} =
        Notepad.Notes.autosave(user, note.id, %{"title" => "Rent Dec"}, note.lock_version)

      {:ok, _} = Notepad.Notes.autosave(user, note.id, %{"title" => "Rent Jan"}, n.lock_version)

      # Each save is already logged (FR-12), while the session is still open.
      {:ok, view, _html} = live(conn, ~p"/admin/activity?action=note_update")
      assert has_element?(view, "#entries .log-session", "Edit")
      assert has_element?(view, "#entries .log-saves", "2 saves")
      assert has_element?(view, "#entries", "Rent Jan")
      refute has_element?(view, "#entries", "Rent Dec")
      assert has_element?(view, "#entry-count", "1 entry")

      assert view
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.query("#entries > tr:not(#entries-empty)")
             |> Enum.count() == 1
    end

    test "shows which fields an edit changed, not the old and new text", %{conn: conn} do
      user = user_fixture()
      note = note_fixture(user, title: "Rent", amount: "100", body: "old words")

      {:ok, _} =
        Notepad.Notes.update_note(user, note.id, %{"amount" => "150", "body" => "new words"})

      {:ok, view, _html} = live(conn, ~p"/admin/activity?action=note_update")
      assert has_element?(view, "#entries .log-changed .log-field", "Amount")
      assert has_element?(view, "#entries .log-changed .log-field", "Body")
      refute has_element?(view, "#entries", "₹100.00")
      refute has_element?(view, "#entries", "₹150.00")
      refute has_element?(view, "#entries", "old words")
      refute has_element?(view, "#entries", "new words")

      # The stored entry still holds both (FR-13).
      [entry] = Notepad.Repo.all_by(Notepad.Audit.Entry, action: "note_update")
      assert %{"old" => _, "new" => _} = entry.details["body"]
    end

    test "shows profile and photo changes in plain words", %{conn: conn} do
      user = user_fixture()

      {:ok, user} =
        Accounts.update_profile(user, %{"first_name" => "Asha", "display_as" => "full"})

      {:ok, _} = Accounts.put_photo(user, Base.decode64!(@png))
      {:ok, _} = Accounts.delete_photo(user)

      {:ok, view, _html} = live(conn, ~p"/admin/activity?action=profile_update")
      assert has_element?(view, "#entries .log-changes dt", "first name")
      assert has_element?(view, "#entries .log-changes dd", "Asha")
      assert has_element?(view, "#entries .log-changes dt", "show name as")
      assert has_element?(view, "#entries .log-changes dd", "first and last name")
      refute render(view) =~ "%{"

      {:ok, view, _html} = live(conn, ~p"/admin/activity?action=photo_change")
      assert has_element?(view, "#entries", "Added a new photo (1 KB)")
      assert has_element?(view, "#entries", "Removed the photo")
      refute render(view) =~ "%{"
    end

    test "shows an import with the file it came from", %{conn: conn} do
      user = user_fixture()
      dir = tmp_folder("activity-import")
      path = Path.join(dir, "people.csv")
      File.write!(path, "Name,Age\r\nAsha,30\r\n")
      {:ok, note, false} = Notepad.Import.import_file(user, %{path: path, name: "people.csv"})

      {:ok, view, _html} = live(conn, ~p"/admin/activity")
      assert has_element?(view, "#filter_action option[value='note_import']", "Note import")

      view |> form("#filter-form", filter: %{action: "note_import"}) |> render_change()
      assert has_element?(view, "#entries", "##{note.id}")
      assert has_element?(view, "#entries .log-note", "From people.csv")
    end
  end

  describe "backup and restore (FR-15, FR-17)" do
    setup do
      File.rm_rf!(Backup.pre_restore_dir())
      File.rm_rf!(Backup.auto_dir())
      %{dir: tmp_folder("live-backup")}
    end

    test "last backup falls back to the newest automatic file", %{conn: conn} do
      File.mkdir_p!(Backup.auto_dir())
      File.write!(Path.join(Backup.auto_dir(), "notepad-poc-backup-2026-12-01_010000.npbak"), "x")

      {:ok, view, _html} = live(conn, ~p"/admin/backup")
      assert has_element?(view, "#stat-last-backup", "Today")
      assert has_element?(view, "#stat-last-backup", "Automatic")
      assert has_element?(view, "#stat-auto", "1 of")
    end

    test "backs up to a chosen folder", %{conn: conn, dir: dir} do
      {:ok, view, _html} = live(conn, ~p"/admin/backup")
      assert has_element?(view, "#stat-last-backup.stat-tile-warn", "Never")
      view |> form("#backup-form", backup: %{folder: dir}) |> render_submit()
      render_async(view)

      assert has_element?(view, "#backup-done")
      assert has_element?(view, "#stat-last-backup", "Today")
      refute has_element?(view, "#stat-last-backup.stat-tile-warn")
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

  describe "Admin pages for a User" do
    # The Admin pages share the signed-in live session with Notes and Account
    # (so moving between them keeps the sidebar still); each page checks the
    # role itself.
    setup do
      %{conn: sign_in(Phoenix.ConnTest.build_conn(), Notepad.Fixtures.user_fixture())}
    end

    test "opening one sends the User back to the notes", %{conn: conn} do
      for path <- [~p"/admin/users", ~p"/admin/activity", ~p"/admin/backup"] do
        assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn, path)
        assert flash["error"] =~ "Admins only"
      end
    end

    test "moving to one from the notes is refused too", %{conn: conn} do
      for path <- [~p"/admin/users", ~p"/admin/activity", ~p"/admin/backup"] do
        {:ok, view, _html} = live(conn, ~p"/")
        assert {:error, {:redirect, %{to: "/"}}} = live_redirect(view, to: path)
      end
    end
  end
end
