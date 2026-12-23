defmodule NotepadWeb.PageController do
  @moduledoc """
  The Terms of Service and Privacy Policy pages. Anyone can read them, signed
  in or not, because the sign-in page links to them.
  """
  use NotepadWeb, :controller

  @effective "23 December 2026"
  @updated "December 2026"

  def terms(conn, _params), do: render_doc(conn, :terms, "Terms of Service")
  def privacy(conn, _params), do: render_doc(conn, :privacy, "Privacy Policy")

  defp render_doc(conn, template, title) do
    signed_in? = conn.assigns[:current_user] != nil
    home = if signed_in?, do: ~p"/", else: ~p"/login"
    back = came_from(conn) || home

    label =
      cond do
        signed_in? -> "Back to OSNotepad"
        String.starts_with?(back, "/login") -> "Back to sign in"
        true -> "Back"
      end

    conn
    |> assign(:page_title, title)
    |> render(template,
      title: title,
      effective: @effective,
      updated: @updated,
      back: back,
      back_label: label
    )
  end

  # The page that linked here, as a path on this server only, so Back returns
  # to it (e.g. Account → About). Never another site, and never Terms or
  # Privacy themselves, which would send Back round in a circle.
  defp came_from(conn) do
    with [referer | _] <- get_req_header(conn, "referer"),
         %URI{host: host, path: "/" <> _ = path} = uri <- URI.parse(referer),
         true <- host == conn.host,
         false <- String.starts_with?(path, "//"),
         false <- path in [~p"/terms", ~p"/privacy"] do
      if uri.query, do: path <> "?" <> uri.query, else: path
    else
      _ -> nil
    end
  end
end
