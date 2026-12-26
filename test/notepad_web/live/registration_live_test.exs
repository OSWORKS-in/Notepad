defmodule NotepadWeb.RegistrationLiveTest do
  @moduledoc """
  Account → Registration (CR-B1 to B7, C4), the reminder banner (CR-B5) and the
  welcome after setup, against a fake registration service.
  """
  use NotepadWeb.ConnCase

  import Phoenix.LiveViewTest
  import Notepad.Fixtures
  alias Notepad.{Notes, Registration, RegistrationStub, Repo}
  alias Notepad.Notes.Note

  @form %{"email" => "owner@example.com", "business_name" => "Ravi Stores", "consent" => "true"}

  setup %{conn: conn} do
    service = RegistrationStub.start()
    %{conn: conn, admin: admin} = signed_in_admin(%{conn: conn})
    %{conn: conn, admin: admin, service: service}
  end

  defp open(conn, path \\ ~p"/account?tab=registration") do
    {:ok, view, _html} = live(conn, path)
    RegistrationStub.allow(view.pid)
    view
  end

  defp register(view) do
    view |> form("#registration-form", registration: @form) |> render_submit()
    view |> form("#verify-form", verify: %{code: RegistrationStub.code()}) |> render_submit()
  end

  test "the tab is for Admins only", %{conn: conn} do
    view = open(conn)
    assert has_element?(view, "#account-tab-registration[aria-selected='true']")
    assert has_element?(view, "#registration-form")
    assert has_element?(view, "#registration-privacy-note")

    %{conn: user_conn} = signed_in_user(%{conn: build_conn()})
    {:ok, view, _} = live(user_conn, ~p"/account?tab=registration")
    refute has_element?(view, "#account-tab-registration")
    refute has_element?(view, "#registration")
    assert has_element?(view, "#account-tab-profile[aria-selected='true']")
  end

  test "register: the form, the code, then registered", %{conn: conn, service: service} do
    view = open(conn)
    assert has_element?(view, "#registration-reminder")

    view
    |> form("#registration-form", registration: %{@form | "consent" => "false"})
    |> render_submit()

    assert has_element?(view, "#registration-form .field-error")
    refute has_element?(view, "#verify-form")

    view |> form("#registration-form", registration: @form) |> render_submit()
    assert has_element?(view, "#registration-code-email", "owner@example.com")

    view |> form("#verify-form", verify: %{code: "000000"}) |> render_submit()
    assert has_element?(view, "#registration-error", "4 tries left")

    view |> form("#verify-form", verify: %{code: RegistrationStub.code()}) |> render_submit()
    assert has_element?(view, "#registration-done")
    assert has_element?(view, "#registration-email", "owner@example.com")
    refute has_element?(view, "#recovery-key-panel")
    refute has_element?(view, "#registration-reminder")
    assert [_key] = RegistrationStub.keys(service)
  end

  test "offline: says so and changes nothing (CR-B7)", %{conn: conn, service: service} do
    RegistrationStub.set(service, :offline, true)
    view = open(conn)
    view |> form("#registration-form", registration: @form) |> render_submit()
    assert has_element?(view, "#registration-error", "No internet connection")
    assert has_element?(view, "#registration-form")
    refute Registration.get()
  end

  test "a key that cannot be emailed is shown once (CR-C4)", %{conn: conn, service: service} do
    RegistrationStub.set(service, :key_offline, true)
    view = open(conn)
    register(view)

    assert has_element?(view, "#recovery-key-panel #recovery-key")
    assert has_element?(view, "#copy-recovery-key[data-copy]")
    view |> element("#recovery-key-done") |> render_click()
    refute has_element?(view, "#recovery-key-panel")
    assert Registration.outbox?()
  end

  test "send a new recovery key: asks first, emails it, the old key stops working",
       %{conn: conn, service: service} do
    view = open(conn)
    register(view)
    [old_key] = RegistrationStub.keys(service)

    view |> element("#registration-new-key") |> render_click()
    assert has_element?(view, "#new-key-dialog")
    view |> element("#new-key-cancel") |> render_click()
    refute has_element?(view, "#new-key-dialog")
    assert RegistrationStub.keys(service) == [old_key]

    view |> element("#registration-new-key") |> render_click()
    view |> element("#new-key-confirm") |> render_click()
    refute has_element?(view, "#new-key-dialog")
    refute has_element?(view, "#recovery-key-panel")
    assert [^old_key, _new] = RegistrationStub.keys(service)
    assert {:error, :invalid} = Registration.check_key(old_key)
  end

  test "a new key that cannot be emailed is shown once", %{conn: conn, service: service} do
    view = open(conn)
    register(view)
    RegistrationStub.set(service, :key_offline, true)

    view |> element("#registration-new-key") |> render_click()
    view |> element("#new-key-confirm") |> render_click()
    assert has_element?(view, "#recovery-key-panel #recovery-key")
  end

  test "a double click on Send new key makes one key", %{conn: conn, service: service} do
    view = open(conn)
    register(view)

    view |> element("#registration-new-key") |> render_click()
    render_click(view, "reg_new_key")
    render_click(view, "reg_new_key")
    assert [_first, _new] = RegistrationStub.keys(service)
  end

  test "a slow key email: the key is shown, and one email goes out",
       %{conn: conn, service: service} do
    view = open(conn)
    register(view)
    RegistrationStub.set(service, :key_held_by, self())
    Application.put_env(:notepad, :registration_key_wait, 20)
    on_exit(fn -> Application.delete_env(:notepad, :registration_key_wait) end)

    view |> element("#registration-new-key") |> render_click()
    view |> element("#new-key-confirm") |> render_click()
    assert has_element?(view, "#recovery-key-panel #recovery-key")
    assert_receive {:key_email, email}, 5_000

    RegistrationStub.release(email)
    assert :nothing = Registration.flush_outbox()
    assert has_element?(view, "#registration-done")
    assert [_first, _new] = RegistrationStub.keys(service)
  end

  test "another Admin sees no new-key button", %{conn: conn} do
    register(open(conn))

    %{conn: other_conn} = signed_in_admin(%{conn: build_conn()})
    {:ok, other, _} = live(other_conn, ~p"/account?tab=registration")
    assert has_element?(other, "#registration-done")
    refute has_element?(other, "#registration-new-key")
  end

  test "change email, then unregister", %{conn: conn, service: service} do
    view = open(conn)
    register(view)

    view |> element("#registration-change") |> render_click()

    view
    |> form("#registration-email-form", registration_email: %{email: "new@example.com"})
    |> render_submit()

    assert has_element?(view, "#registration-code-email", "new@example.com")
    view |> form("#verify-form", verify: %{code: RegistrationStub.code()}) |> render_submit()
    assert has_element?(view, "#registration-email", "new@example.com")
    assert length(RegistrationStub.keys(service)) == 2

    view |> element("#registration-remove") |> render_click()
    assert has_element?(view, "#unregister-dialog")
    view |> element("#unregister-confirm") |> render_click()
    refute has_element?(view, "#registration-done")
    assert has_element?(view, "#registration-form")
    refute Registration.registered?()
  end

  test "a verified tick beside the registering Admin's name", %{conn: conn, admin: admin} do
    view = open(conn)
    refute has_element?(view, "#nav-account-verified")
    {:ok, profile, _} = live(conn, ~p"/account")
    refute has_element?(profile, "#account-verified")

    register(view)
    assert has_element?(view, "#nav-account-verified[phx-hook]")
    assert has_element?(view, "#nav-account-verified-tip[role=tooltip]", "Verified")
    {:ok, profile, _} = live(conn, ~p"/account")
    assert has_element?(profile, "#account-verified-tip[role=tooltip]", "Verified")

    {:ok, users, _} = live(conn, ~p"/admin/users")
    assert has_element?(users, "#user-verified-#{admin.id}")
    assert has_element?(users, "#nav-account-verified")

    %{conn: other_conn} = signed_in_admin(%{conn: build_conn()})
    {:ok, other, _} = live(other_conn, ~p"/")
    refute has_element?(other, "#nav-account-verified"), "only the Admin who registered"

    view |> element("#registration-remove") |> render_click()
    view |> element("#unregister-confirm") |> render_click()
    refute has_element?(view, "#nav-account-verified")
  end

  describe "the verified tick on the Notes page" do
    setup %{admin: admin} do
      %{conn: other_conn, admin: other} = signed_in_admin(%{conn: build_conn()})
      %{conn: user_conn, user: user} = signed_in_user(%{conn: build_conn()})

      %{
        other_conn: other_conn,
        user_conn: user_conn,
        mine: note_fixture(admin),
        others: note_fixture(other),
        users: note_fixture(user)
      }
    end

    # The open note, with the Info tab of its panel.
    defp open_note(conn, note) do
      {:ok, view, _} = live(conn, ~p"/notes/#{note}")
      view |> element("#panel-tab-info") |> render_click()
      assert has_element?(view, "#info-created")
      view
    end

    defp row_tick(note), do: "#notes-#{note.id} .note-row-owner .verified-tick"

    test "only by the registered Admin's name, for every Admin", ctx do
      register(open(ctx.conn))

      for conn <- [ctx.conn, ctx.other_conn] do
        view = open_note(conn, ctx.mine)
        assert has_element?(view, row_tick(ctx.mine), "(verified)")
        refute has_element?(view, row_tick(ctx.others))
        refute has_element?(view, row_tick(ctx.users))
        assert has_element?(view, "#note-owner-verified-tip[role=tooltip]", "Verified")
        assert has_element?(view, "#info-created #info-created-verified")
        assert has_element?(view, "#info-edited #info-edited-verified")
        refute has_element?(view, "#note-editor-verified"), "nobody else edited it"
      end

      for note <- [ctx.others, ctx.users] do
        view = open_note(ctx.conn, note)
        refute has_element?(view, ".editor-meta .verified-tick")
        refute has_element?(view, "#note-panel .verified-tick")
      end
    end

    test "in a row it is no button, so a click opens the note", ctx do
      register(open(ctx.conn))
      {:ok, view, _} = live(ctx.conn, ~p"/")

      assert has_element?(view, row_tick(ctx.mine))
      refute has_element?(view, row_tick(ctx.mine) <> "[role=button]")
      refute has_element?(view, row_tick(ctx.mine) <> "[tabindex]")
      refute has_element?(view, row_tick(ctx.mine) <> "[phx-hook]")
    end

    test "by the name of the person who made the last edit", ctx do
      register(open(ctx.conn))
      attrs = %{"title" => "Checked"}
      {:ok, _} = Notes.autosave(ctx.admin, ctx.users.id, attrs, ctx.users.lock_version)

      # The User sees who edited their note too.
      for conn <- [ctx.conn, ctx.user_conn] do
        view = open_note(conn, ctx.users)
        assert has_element?(view, "#note-editor-verified")
        assert has_element?(view, "#info-edited-verified")
        refute has_element?(view, "#note-owner-verified")
        refute has_element?(view, "#info-created-verified")
      end
    end

    test "nowhere when nobody is registered, and gone after unregistering", ctx do
      # A note without a last editor must not match "no registered Admin".
      Repo.update_all(Note, set: [updated_by_id: nil])
      no_tick = "#notes .verified-tick, .editor-meta .verified-tick, #note-panel .verified-tick"

      refute has_element?(open_note(ctx.conn, ctx.mine), no_tick)

      view = open(ctx.conn)
      register(view)
      assert has_element?(open_note(ctx.conn, ctx.mine), "#note-owner-verified")
      refute has_element?(open_note(ctx.conn, ctx.users), "#note-panel .verified-tick")

      view |> element("#registration-remove") |> render_click()
      view |> element("#unregister-confirm") |> render_click()
      refute has_element?(open_note(ctx.conn, ctx.mine), no_tick)
    end
  end

  test "the registering Admin's password help points to the key", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/account?tab=password")
    assert has_element?(view, "#password-forgot-help", "contact OSWORKS support")

    register(open(conn))
    {:ok, view, _} = live(conn, ~p"/account?tab=password")
    assert has_element?(view, "#password-forgot-help", "Use recovery key")
  end

  describe "reminder banner (CR-B5)" do
    test "shown to Admins, hidden for 30 days on request", %{conn: conn} do
      view = open(conn, ~p"/")
      assert has_element?(view, "#registration-reminder")

      assert has_element?(
               view,
               "#registration-reminder-open[href='/account?tab=registration']"
             )

      view |> element("#registration-reminder-hide") |> render_click()
      refute has_element?(view, "#registration-reminder")

      {:ok, view, _} = live(conn, ~p"/admin/users")
      refute has_element?(view, "#registration-reminder")
    end

    test "never shown to Users" do
      %{conn: user_conn} = signed_in_user(%{conn: build_conn()})
      {:ok, view, _} = live(user_conn, ~p"/")
      refute has_element?(view, "#registration-reminder")
    end
  end

  describe "welcome after setup (CR-B1)" do
    test "Register or Skip for now; the reminder still shows", %{conn: conn} do
      view = open(conn, ~p"/account?tab=registration&welcome=1")
      assert has_element?(view, "#registration-welcome")
      assert has_element?(view, "#registration-form")

      assert {:error, {:live_redirect, %{to: "/"}}} =
               view |> element("#registration-skip") |> render_click()

      # Skipping doesn't hide the reminder (RT-13).
      {:ok, view, _} = live(conn, ~p"/")
      assert has_element?(view, "#registration-reminder")
    end
  end
end
