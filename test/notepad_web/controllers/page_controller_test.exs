defmodule NotepadWeb.PageControllerTest do
  use NotepadWeb.ConnCase

  alias Notepad.Notes

  describe "Terms and Privacy" do
    setup do
      user_fixture()
      :ok
    end

    test "can be read signed out", %{conn: conn} do
      for path <- [~p"/terms", ~p"/privacy"] do
        body = html_response(get(conn, path), 200)
        assert body =~ ~s(id="doc")
      end
    end

    test "can be read signed in", %{conn: conn} do
      conn = sign_in(conn, user_fixture())
      assert html_response(get(conn, ~p"/privacy"), 200) =~ ~s(id="doc")
    end

    test "are linked from sign in", %{conn: conn} do
      body = html_response(get(conn, ~p"/login"), 200)
      assert body =~ ~s(href="/terms")
      assert body =~ ~s(href="/privacy")
    end
  end

  describe "note images" do
    setup %{conn: conn} do
      owner = user_fixture()
      note = note_fixture(owner, title: "With a picture")
      png = <<0x89, "PNG\r\n", 0x1A, "\n", 0::size(64)>>
      {:ok, asset} = Notes.add_asset(owner, note.id, %{filename: "a.png", data: png})
      %{conn: conn, owner: owner, note: note, asset: asset, png: png}
    end

    test "are sent to someone who may open the note", ctx do
      conn = get(sign_in(ctx.conn, ctx.owner), ~p"/notes/#{ctx.note.id}/assets/#{ctx.asset.id}")
      assert response(conn, 200) == ctx.png
      assert get_resp_header(conn, "content-type") == ["image/png"]
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    end

    test "are refused to other users", ctx do
      conn =
        get(sign_in(ctx.conn, user_fixture()), ~p"/notes/#{ctx.note.id}/assets/#{ctx.asset.id}")

      assert response(conn, 403)
    end

    test "are not found under another note", ctx do
      other = note_fixture(ctx.owner, title: "Other")
      conn = get(sign_in(ctx.conn, ctx.owner), ~p"/notes/#{other.id}/assets/#{ctx.asset.id}")
      assert response(conn, 404)
    end

    test "need a signed-in user", ctx do
      conn = get(ctx.conn, ~p"/notes/#{ctx.note.id}/assets/#{ctx.asset.id}")
      assert redirected_to(conn) == ~p"/login"
    end
  end
end
