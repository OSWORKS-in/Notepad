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

    test "describe every export format and give no support recovery command", %{conn: conn} do
      terms = conn |> get(~p"/terms") |> html_response(200)
      assert terms =~ "PDF, Word, Excel or CSV"
      assert terms =~ "terms-files"

      for path <- [~p"/terms", ~p"/privacy"] do
        body = conn |> get(path) |> html_response(200)
        refute body =~ "recover-admin"
        refute body =~ "sudo"
      end
    end

    test "are a plain document with numbered sections, the brand at the top and a footer", %{
      conn: conn
    } do
      for {path, first, other} <- [
            {~p"/terms", "terms-who", "/privacy"},
            {~p"/privacy", "privacy-what", "/terms"}
          ] do
        body = conn |> get(path) |> html_response(200)
        doc = LazyHTML.from_document(body)

        assert [_] = doc |> LazyHTML.query("section##{first}.doc-section") |> Enum.to_list()
        assert [_] = doc |> LazyHTML.query("h2##{first}-title") |> Enum.to_list()
        assert [_] = doc |> LazyHTML.query(".doc-top #doc-logo") |> Enum.to_list()
        assert [] = doc |> LazyHTML.query("#doc-print, [data-print]") |> Enum.to_list()

        # Back, at the top right: to sign in, for someone signed out.
        assert [back] =
                 doc |> LazyHTML.query(".doc-top #doc-top-back[href='/login']") |> Enum.to_list()

        assert LazyHTML.text(back) =~ "Back to sign in"
        assert [] = doc |> LazyHTML.query("#doc-toc, #doc-summary, .doc-point") |> Enum.to_list()
        assert body =~ "OSWORKS"
        assert body =~ "office@osworks.in"
        refute body =~ "OS Works"
        refute body =~ ~r/digister/i

        # The footer: copyright and the other page. The way back is at the top only.
        assert [_] =
                 doc
                 |> LazyHTML.query("#doc-footer #doc-other[href='#{other}']")
                 |> Enum.to_list()

        assert [] = doc |> LazyHTML.query("#doc-footer-back") |> Enum.to_list()
        refute doc |> LazyHTML.query("#doc-footer") |> LazyHTML.text() =~ "Back to"

        assert doc |> LazyHTML.query("#doc-footer") |> LazyHTML.text() =~
                 "OSNotepad by osworks.in"
      end
    end

    test "number their sections in order", %{conn: conn} do
      for {path, count} <- [{~p"/terms", 14}, {~p"/privacy", 13}] do
        doc = conn |> get(path) |> html_response(200) |> LazyHTML.from_document()
        titles = doc |> LazyHTML.query(".doc-section h2") |> Enum.map(&LazyHTML.text/1)

        assert length(titles) == count

        for {title, n} <- Enum.with_index(titles, 1) do
          assert String.starts_with?(title, "#{n}. ")
        end
      end
    end

    test "Privacy explains the optional registration (change request B)", %{conn: conn} do
      doc = conn |> get(~p"/privacy") |> html_response(200) |> LazyHTML.from_document()
      text = doc |> LazyHTML.query("section#privacy-registration") |> LazyHTML.text()

      assert text =~ "email address"
      assert text =~ "recovery key"
      assert text =~ "never receives notes"
      assert text =~ "encrypted connection"
    end

    test "say what 0.7.0 stores and shows, and promise nothing the app lacks", %{conn: conn} do
      section = fn path, id ->
        conn
        |> get(path)
        |> html_response(200)
        |> LazyHTML.from_document()
        |> LazyHTML.query("section##{id}")
        |> LazyHTML.text()
        |> String.replace(~r/\s+/, " ")
      end

      assert section.(~p"/terms", "terms-what") =~ "an order of your own"
      assert section.(~p"/terms", "terms-content") =~ "separate note"

      history = section.(~p"/terms", "terms-history")
      assert history =~ "Windows, Linux or macOS"
      assert history =~ "Duplicates made from the note are not deleted with it"
      # The activity log cannot be exported.
      refute history =~ "read and export"

      stored = section.(~p"/privacy", "privacy-what")
      assert stored =~ "your own order"
      assert stored =~ "Windows, Linux or macOS"

      security = section.(~p"/privacy", "privacy-security")
      assert security =~ "error log is stored with OSNotepad's data on Linux"
      refute security =~ ".local/state"

      visible = section.(~p"/privacy", "privacy-visible")
      assert visible =~ "an Admin can duplicate any note, including yours"
      assert visible =~ "is not visible to you"
      assert visible =~ "does not show the text of each change"

      # Accounts are switched off, never deleted.
      assert section.(~p"/privacy", "privacy-retention") =~ "switched off, but not deleted"
      assert section.(~p"/privacy", "privacy-rights") =~ "account switched off"
    end

    test "speak to the reader as a customer, politely and in full sentences", %{conn: conn} do
      for path <- [~p"/terms", ~p"/privacy"] do
        text =
          conn
          |> get(path)
          |> html_response(200)
          |> LazyHTML.from_document()
          |> LazyHTML.query("#doc")
          |> LazyHTML.text()
          |> String.replace(~r/\s+/, " ")

        for blunt <- [
              ~r/\bdo not use OSNotepad/i,
              ~r/\bDo not\b/,
              ~r/\bNobody\b/i,
              ~r/tell your Admin/i
            ] do
          refute text =~ blunt
        end

        assert text =~ ~r/\bplease\b/i
        assert text =~ "Your Admin will be glad to help"
      end
    end

    test "can be read signed in", %{conn: conn} do
      conn = sign_in(conn, user_fixture())
      doc = conn |> get(~p"/privacy") |> html_response(200) |> LazyHTML.from_document()

      assert [_] = doc |> LazyHTML.query("#doc") |> Enum.to_list()
      assert [] = doc |> LazyHTML.query("#doc-footer-back") |> Enum.to_list()
      assert [top] = doc |> LazyHTML.query("#doc-top-back[href='/']") |> Enum.to_list()
      assert LazyHTML.text(top) =~ "Back to OSNotepad"
    end

    test "Back returns to the page that linked here, on this server only", %{conn: conn} do
      conn = sign_in(conn, user_fixture())

      back = fn referer ->
        conn
        |> put_req_header("referer", referer)
        |> get(~p"/terms")
        |> html_response(200)
        |> LazyHTML.from_document()
        |> LazyHTML.query("#doc-top-back")
        |> LazyHTML.attribute("href")
      end

      assert back.("http://www.example.com/account?tab=about") == ["/account?tab=about"]
      assert back.("https://evil.example.org/account") == ["/"]
      assert back.("http://www.example.com/privacy") == ["/"]
      assert back.("http://www.example.com//evil.example.org") == ["/"]
      assert back.("not a url") == ["/"]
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
