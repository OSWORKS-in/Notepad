defmodule NotepadWeb.PageController do
  @moduledoc """
  The Terms of Service and Privacy Policy pages. Anyone can read them, signed
  in or not, because the sign-in page links to them.
  """
  use NotepadWeb, :controller

  @updated "18 December 2026"

  def terms(conn, _params), do: render_doc(conn, :terms, "Terms of Service")
  def privacy(conn, _params), do: render_doc(conn, :privacy, "Privacy Policy")

  defp render_doc(conn, template, title) do
    {back, back_label} =
      if conn.assigns[:current_user],
        do: {~p"/", "Back to Notepad"},
        else: {~p"/login", "Back to sign in"}

    conn
    |> assign(:page_title, title)
    |> render(template, title: title, updated: @updated, back: back, back_label: back_label)
  end
end
