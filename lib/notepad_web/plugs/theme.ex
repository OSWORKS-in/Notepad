defmodule NotepadWeb.Plugs.Theme do
  @moduledoc """
  Reads the colour theme the user picked (light, dark or system) from the
  `np_theme` cookie and assigns it as `:theme`, so the root layout can render
  `<html class="dark">` straight away, with no flash of the wrong colours.

  The cookie is written by app.js when the theme switch in the sidebar is
  used. It lives in the webview's own store (one per OS user) and holds no
  secret; anything other than the three known values means "system".
  """

  import Plug.Conn

  @cookie "np_theme"
  @themes ~w(light dark system)

  def init(opts), do: opts

  def call(conn, _opts) do
    conn = fetch_cookies(conn)
    assign(conn, :theme, normalize(conn.cookies[@cookie]))
  end

  @doc "Returns a known theme name; anything else becomes \"system\"."
  def normalize(theme) when theme in @themes, do: theme
  def normalize(_), do: "system"
end
