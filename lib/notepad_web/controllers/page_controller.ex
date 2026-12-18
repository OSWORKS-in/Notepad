defmodule NotepadWeb.PageController do
  @moduledoc """
  The Terms of Service and Privacy Policy pages. Anyone can read them, signed
  in or not, because the sign-in page links to them.
  """
  use NotepadWeb, :controller

  @effective "18 December 2026"
  @updated "December 2026"

  def terms(conn, _params), do: render_doc(conn, :terms, "Terms of Service")
  def privacy(conn, _params), do: render_doc(conn, :privacy, "Privacy Policy")

  defp render_doc(conn, template, title) do
    back = if conn.assigns[:current_user], do: ~p"/", else: ~p"/login"

    conn
    |> assign(:page_title, title)
    |> render(template,
      title: title,
      effective: @effective,
      updated: @updated,
      back: back
    )
  end
end
