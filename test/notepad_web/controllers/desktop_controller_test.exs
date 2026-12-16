defmodule NotepadWeb.DesktopControllerTest do
  use NotepadWeb.ConnCase, async: true

  # The window reaches /desktop/auth from the splash page, which has Tauri's own
  # origin, so the redirect to "/" is part of a cross-site chain. A Strict
  # cookie would be held back there and the guard would refuse the window.
  test "the window's session cookie is SameSite=Lax and HttpOnly", %{conn: conn} do
    conn = get(conn, ~p"/desktop/auth?t=anything")
    assert redirected_to(conn) == ~p"/"

    cookie = conn |> get_resp_header("set-cookie") |> Enum.find(&(&1 =~ "_notepad_key="))
    assert cookie, "no session cookie was set"
    assert cookie =~ ~r/SameSite=Lax/i
    assert cookie =~ ~r/HttpOnly/i
  end
end
