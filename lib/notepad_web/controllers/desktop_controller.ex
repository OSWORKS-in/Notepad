defmodule NotepadWeb.DesktopController do
  @moduledoc "The window's first request: trades the launch token for a session (NFR-08)."
  use NotepadWeb, :controller

  alias NotepadWeb.DesktopGuard

  def auth(conn, params) do
    if not DesktopGuard.enabled?() or DesktopGuard.consume_token(params["t"]) do
      conn
      |> configure_session(renew: true)
      |> put_session(DesktopGuard.session_key(), DesktopGuard.boot_id())
      |> redirect(to: ~p"/")
    else
      conn
      |> put_resp_content_type("text/plain")
      |> send_resp(403, "Forbidden. OSNotepad can only be used from its own window.\n")
    end
  end
end
