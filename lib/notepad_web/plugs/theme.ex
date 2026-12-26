defmodule NotepadWeb.Plugs.Theme do
  @moduledoc """
  Reads the colour theme the user picked (light, dark or system) from the
  `np_theme` cookie and assigns it as `:theme`, so the root layout can render
  `<html class="dark">` straight away, with no flash of the wrong colours.

  The cookie is written by app.js when the theme switch on the Account page is
  used. It lives in the webview's own store (one per OS user) and holds no
  secret; anything other than the three known values means "system".

  It also carries the note side panel's open or closed state (the `np_panel`
  cookie, written by app.js) into the session, where the notes screen reads
  it when it mounts, so the panel is drawn the right way from the first
  frame. With no cookie the panel is closed; `NotepadWeb.UserAuth` deletes
  the cookie at sign-in and sign-out, so each sign-in starts with it closed.
  """

  import Plug.Conn

  @cookie "np_theme"
  @themes ~w(light dark system)
  @panel_cookie "np_panel"

  def init(opts), do: opts

  def call(conn, _opts) do
    conn = fetch_cookies(conn)

    conn
    |> assign(:theme, normalize(conn.cookies[@cookie]))
    |> sync_panel(conn.cookies[@panel_cookie])
  end

  defp sync_panel(conn, value) when value in ["open", "closed"] do
    if get_session(conn, "note_panel") == value,
      do: conn,
      else: put_session(conn, "note_panel", value)
  end

  defp sync_panel(conn, _value), do: conn

  @doc "Returns a known theme name; anything else becomes \"system\"."
  def normalize(theme) when theme in @themes, do: theme
  def normalize(_), do: "system"
end
