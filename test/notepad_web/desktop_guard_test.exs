defmodule NotepadWeb.DesktopGuardTest do
  # Changes application env and the guard's global token state.
  use NotepadWeb.ConnCase, async: false
  @moduletag :capture_log

  alias NotepadWeb.DesktopGuard

  @token String.duplicate("k", 43)

  setup do
    Application.put_env(:notepad, :desktop_guard, true)
    Application.put_env(:notepad, :launch_token, @token)
    DesktopGuard.setup()

    on_exit(fn ->
      Application.put_env(:notepad, :desktop_guard, false)
      Application.delete_env(:notepad, :launch_token)
      DesktopGuard.setup()
    end)
  end

  test "a browser (any other host or port) gets 403 for every page (NFR-08, AT-09)", %{conn: conn} do
    for path <- ["/", "/login", "/setup", "/desktop/auth?t=#{@token}"] do
      conn = get(conn, path)
      assert conn.status == 403, "expected 403 for #{path}"
      assert conn.resp_body =~ "only be used from its own window"
    end
  end

  # The live socket is matched before the plug pipeline. It is covered by
  # check_origin (valid_origin?/1, below) and by this mount check.
  test "a live screen will not mount for a signed-in session from outside the window" do
    user = user_fixture()
    token = Notepad.Accounts.create_session(user)

    socket = %Phoenix.LiveView.Socket{
      endpoint: NotepadWeb.Endpoint,
      router: NotepadWeb.Router,
      private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}}
    }

    assert {:halt, _} =
             NotepadWeb.UserAuth.on_mount(:require_user, %{}, %{"user_token" => token}, socket)

    window = %{"user_token" => token, DesktopGuard.session_key() => DesktopGuard.boot_id()}
    assert {:cont, _} = NotepadWeb.UserAuth.on_mount(:require_user, %{}, window, socket)
  end

  test "the launch token works once only" do
    refute DesktopGuard.consume_token("wrong")
    refute DesktopGuard.consume_token(nil)
    assert DesktopGuard.consume_token(@token)
    refute DesktopGuard.consume_token(@token)
  end

  test "a short configured token is never accepted" do
    Application.put_env(:notepad, :launch_token, "short")
    refute DesktopGuard.consume_token("short")
  end

  test "only a session made by this run's token counts as the window" do
    refute DesktopGuard.window_session?(%{})
    refute DesktopGuard.window_session?(%{"desktop" => "an old boot id"})
    assert DesktopGuard.window_session?(%{"desktop" => DesktopGuard.boot_id()})
  end

  test "live connections are only accepted from our own origin" do
    refute DesktopGuard.valid_origin?(URI.parse("http://localhost:4000"))
    refute DesktopGuard.valid_origin?(URI.parse("https://127.0.0.1"))
    refute DesktopGuard.valid_origin?(URI.parse("http://evil.example"))
  end

  test "when switched off (dev, test) every session counts" do
    Application.put_env(:notepad, :desktop_guard, false)
    assert DesktopGuard.window_session?(%{})
  end
end
