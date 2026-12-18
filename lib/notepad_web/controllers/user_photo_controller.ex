defmodule NotepadWeb.UserPhotoController do
  @moduledoc """
  Sends a user's profile photo to any signed-in user. The URL carries the
  time the photo was set (`?v=`), so the browser may keep it: a new photo
  gets a new URL. The type is the one found from the file's bytes.
  """
  use NotepadWeb, :controller

  alias Notepad.Accounts

  def show(conn, %{"id" => id}) do
    case Accounts.get_photo(conn.assigns.current_user, id) do
      {:ok, photo} ->
        conn
        |> put_resp_content_type(photo.content_type, nil)
        |> put_resp_header("cache-control", "private, max-age=31536000, immutable")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")
        |> send_resp(200, photo.data)

      {:error, :forbidden} ->
        send_resp(conn, 403, "")

      {:error, :not_found} ->
        send_resp(conn, 404, "")
    end
  end
end
