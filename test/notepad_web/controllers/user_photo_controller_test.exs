defmodule NotepadWeb.UserPhotoControllerTest do
  use NotepadWeb.ConnCase

  alias Notepad.Accounts

  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
       )

  setup :signed_in_user

  test "a signed-in user sees another user's photo with its type", %{conn: conn} do
    other = user_fixture()
    {:ok, _} = Accounts.put_photo(other, @png)

    conn = get(conn, ~p"/users/#{other.id}/photo")

    assert response(conn, 200) == @png
    assert response_content_type(conn, :png)
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert [cache] = get_resp_header(conn, "cache-control")
    assert cache =~ "private"
  end

  test "no photo is a 404", %{conn: conn, user: user} do
    conn = get(conn, ~p"/users/#{user.id}/photo")
    assert response(conn, 404)
  end

  test "signed out, it goes to the sign-in page", %{user: user} do
    conn = get(build_conn(), ~p"/users/#{user.id}/photo")
    assert redirected_to(conn) == ~p"/login"
  end
end
