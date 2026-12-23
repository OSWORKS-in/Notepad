defmodule NotepadWeb.SessionControllerTest do
  use NotepadWeb.ConnCase

  alias Notepad.{Accounts, Repo}
  alias Notepad.Accounts.{Session, User}

  describe "first run (FR-01)" do
    test "everything leads to setup until the first Admin exists", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/")) == ~p"/setup"
      assert redirected_to(get(conn, ~p"/login")) == ~p"/setup"
      body = html_response(get(conn, ~p"/setup"), 200)
      assert body =~ ~s(id="setup-form")
      # Both password boxes can be shown.
      assert length(Regex.scan(~r/data-reveal/, body)) == 2
    end

    test "setup creates the Admin and signs them in", %{conn: conn} do
      conn =
        post(conn, ~p"/setup", %{
          "user" => %{
            "username" => "owner",
            "password" => valid_password(),
            "password_confirmation" => valid_password(),
            "role" => "user"
          }
        })

      # Straight to the offer to register (CR-B1).
      assert redirected_to(conn) == ~p"/account?tab=registration&welcome=1"
      assert %User{role: :admin} = Repo.get_by(User, username: "owner")
      assert get_session(conn, "user_token")
    end

    test "setup shows errors and creates nobody when passwords differ", %{conn: conn} do
      conn =
        post(conn, ~p"/setup", %{
          "user" => %{
            "username" => "owner",
            "password" => valid_password(),
            "password_confirmation" => "other one"
          }
        })

      assert html_response(conn, 422) =~ "not the same"
      assert Accounts.first_run?()
    end

    test "setup is closed once a user exists", %{conn: conn} do
      user_fixture()
      assert redirected_to(get(conn, ~p"/setup")) == ~p"/login"

      conn =
        post(conn, ~p"/setup", %{
          "user" => %{"username" => "evil", "password" => valid_password()}
        })

      assert redirected_to(conn) == ~p"/login"
      refute Repo.get_by(User, username: "evil")
    end
  end

  describe "sign in" do
    setup do
      %{user: user_fixture(username: "lakshmi")}
    end

    test "with the right password", %{conn: conn} do
      conn =
        post(conn, ~p"/login", %{
          "session" => %{"username" => "Lakshmi", "password" => valid_password()}
        })

      assert redirected_to(conn) == ~p"/"

      assert {:ok, %User{username: "lakshmi"}} =
               Accounts.session_user(get_session(conn, "user_token"))
    end

    test "starts with the note side panel closed", %{conn: conn} do
      conn =
        conn
        |> put_req_cookie("np_panel", "open")
        |> post(~p"/login", %{
          "session" => %{"username" => "lakshmi", "password" => valid_password()}
        })

      assert redirected_to(conn) == ~p"/"
      assert %{max_age: 0} = conn.resp_cookies["np_panel"]
      refute get_session(conn, "note_panel")
    end

    test "with a wrong password shows one plain message", %{conn: conn} do
      conn =
        post(conn, ~p"/login", %{"session" => %{"username" => "lakshmi", "password" => "wrong"}})

      body = html_response(conn, 422)
      assert body =~ ~s(id="login-error")
      assert body =~ "The username or password is not right."
      refute get_session(conn, "user_token")
    end

    test "the fifth failure locks the username (FR-03)", %{conn: conn} do
      for _ <- 1..4 do
        post(conn, ~p"/login", %{"session" => %{"username" => "lakshmi", "password" => "wrong"}})
      end

      conn =
        post(conn, ~p"/login", %{"session" => %{"username" => "lakshmi", "password" => "wrong"}})

      assert html_response(conn, 422) =~ "locked for 5 minutes"
    end

    test "a used temporary password gets its own message (CR-A2)", %{conn: conn, user: user} do
      {:ok, _, temp} = Accounts.reset_password(admin_fixture(), user.id)
      {:ok, _} = Accounts.authenticate("lakshmi", temp)

      conn =
        post(conn, ~p"/login", %{"session" => %{"username" => "lakshmi", "password" => temp}})

      body = html_response(conn, 422)
      assert body =~ "This temporary password has been used or has expired."
      refute get_session(conn, "user_token")
    end

    test "Forgot password? explains who can help (CR-E1)", %{conn: conn} do
      doc = conn |> get(~p"/login") |> html_response(200) |> LazyHTML.from_document()
      assert [href] = doc |> LazyHTML.query("#forgot-link") |> LazyHTML.attribute("href")

      doc = conn |> get(href) |> html_response(200) |> LazyHTML.from_document()
      assert LazyHTML.query(doc, "#forgot-user") |> Enum.count() == 1
      assert LazyHTML.query(doc, "#forgot-admin") |> Enum.count() == 1
      assert LazyHTML.query(doc, "#forgot-back[href='/login']") |> Enum.count() == 1
      # One page for everyone: it asks for no username, so it reveals nobody.
      assert LazyHTML.query(doc, "input") |> Enum.count() == 0
    end

    test "every password box has a show-password button", %{conn: conn} do
      body = html_response(get(conn, ~p"/login"), 200)
      assert body =~ ~r/id="session_password".*?data-reveal/s
    end

    test "the page shows only the brand, the form and the version", %{conn: conn} do
      doc = conn |> get(~p"/login") |> html_response(200) |> LazyHTML.from_document()

      assert LazyHTML.query(doc, "#app-version") |> Enum.count() == 1
      assert LazyHTML.query(doc, "#login-agree") |> Enum.count() == 1
      assert LazyHTML.query(doc, "#theme-switch") |> Enum.count() == 0
      refute LazyHTML.text(doc) =~ "by OSWORKS"

      # The app's name once, not "OSNotepad · OSNotepad".
      assert doc |> LazyHTML.query("title") |> LazyHTML.text() |> String.trim() == "OSNotepad"
    end

    test "Remember me keeps only the username for next time", %{conn: conn} do
      conn =
        post(conn, ~p"/login", %{
          "session" => %{
            "username" => "lakshmi",
            "password" => valid_password(),
            "remember_me" => "true"
          }
        })

      assert %{value: value, http_only: true} = conn.resp_cookies["np_remember"]
      refute value =~ "lakshmi"

      # Signed out, the sign-in page starts with the username filled in.
      next = conn |> recycle() |> delete(~p"/logout") |> recycle() |> get(~p"/login")
      body = html_response(next, 200)
      assert body =~ ~s(value="lakshmi")
      assert body =~ ~r/id="session_remember_me"[^>]*checked/

      # Signing in without it forgets the username.
      conn =
        build_conn()
        |> put_req_cookie("np_remember", value)
        |> post(~p"/login", %{
          "session" => %{
            "username" => "lakshmi",
            "password" => valid_password(),
            "remember_me" => "false"
          }
        })

      assert %{max_age: 0} = conn.resp_cookies["np_remember"]
    end

    test "a wrong password leaves the remembered username alone", %{conn: conn} do
      conn =
        post(conn, ~p"/login", %{"session" => %{"username" => "lakshmi", "password" => "wrong"}})

      refute Map.has_key?(conn.resp_cookies, "np_remember")
    end

    test "a signed-in user is sent past the login page", %{conn: conn, user: user} do
      assert redirected_to(get(sign_in(conn, user), ~p"/login")) == ~p"/"
    end
  end

  describe "sign out (FR-04)" do
    test "ends the session", %{conn: conn} do
      user = user_fixture()
      conn = sign_in(conn, user)
      conn = delete(conn, ~p"/logout")
      assert redirected_to(conn) == ~p"/login"
      assert Repo.aggregate(Session, :count) == 0
      assert %{max_age: 0} = conn.resp_cookies["np_panel"]
    end

    test "after 15 idle minutes the next page goes to sign in with a message", %{conn: conn} do
      conn = sign_in(conn, user_fixture())

      Repo.update_all(Session,
        set: [last_seen_at: DateTime.add(DateTime.utc_now(), -16 * 60, :second)]
      )

      conn = get(conn, ~p"/")
      assert redirected_to(conn) == ~p"/login"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "15 minutes"
    end
  end
end
