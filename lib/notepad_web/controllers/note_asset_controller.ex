defmodule NotepadWeb.NoteAssetController do
  @moduledoc """
  Sends an image from a note, only to someone who may open the note
  (`Notepad.Notes.get_asset/3` checks). The type is the one found from the
  file's bytes when it was added, and the browser is told not to guess.
  """
  use NotepadWeb, :controller

  alias Notepad.Notes

  def show(conn, %{"note_id" => note_id, "id" => id}) do
    case Notes.get_asset(conn.assigns.current_user, note_id, id) do
      {:ok, asset} ->
        conn
        |> put_resp_content_type(asset.content_type, nil)
        |> put_resp_header("cache-control", "private, max-age=86400")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")
        |> put_resp_header(
          "content-disposition",
          ~s(inline; filename="#{String.replace(asset.filename, ~r/[^\w.\- ]/u, "_")}")
        )
        |> send_resp(200, asset.data)

      {:error, :forbidden} ->
        send_resp(conn, 403, "")

      {:error, :not_found} ->
        send_resp(conn, 404, "")
    end
  end
end
