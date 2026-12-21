defmodule NotepadWeb.SessionController do
  @moduledoc """
  Sign in (FR-02, FR-03) and sign out (FR-04).

  "Remember me" keeps only the **username** in a signed cookie for a year, so
  the next sign-in on this computer starts at the password box. It does not
  keep anyone signed in: the 15-minute idle sign-out (FR-04) still applies.
  """
  use NotepadWeb, :controller
  import Phoenix.Component, only: [to_form: 2]

  alias Notepad.{Accounts, LocalTime}
  alias NotepadWeb.UserAuth

  @remember_cookie "np_remember"
  @remember_options [sign: true, max_age: 365 * 24 * 60 * 60, http_only: true, same_site: "Lax"]

  def new(conn, _params) do
    if Accounts.first_run?() do
      redirect(conn, to: ~p"/setup")
    else
      remembered = remembered_username(conn)

      render(conn, :new,
        form: to_form(%{"username" => remembered || ""}, as: :session),
        remember: remembered != nil,
        error: nil
      )
    end
  end

  def create(conn, %{"session" => %{"username" => username, "password" => password} = params}) do
    remember = params["remember_me"] == "true"

    case Accounts.authenticate(username, password) do
      {:ok, user} ->
        conn
        |> remember_username(remember, user.username)
        |> UserAuth.sign_in(user)

      {:error, reason} ->
        conn
        |> put_status(:unprocessable_entity)
        |> render(:new,
          form: to_form(%{"username" => username}, as: :session),
          remember: remember,
          error: message(reason)
        )
    end
  end

  def create(conn, _params), do: redirect(conn, to: ~p"/login")

  def delete(conn, _params), do: UserAuth.sign_out(conn)

  @doc "Forgot password? help: users ask their Admin; an Admin contacts support (CR-E1)."
  def forgot(conn, _params),
    do: render(conn, :forgot, masked_email: Notepad.Registration.masked_email())

  defp remembered_username(conn) do
    conn = fetch_cookies(conn, signed: [@remember_cookie])

    case conn.cookies[@remember_cookie] do
      name when is_binary(name) and name != "" -> name
      _ -> nil
    end
  end

  defp remember_username(conn, true, username),
    do: put_resp_cookie(conn, @remember_cookie, username, @remember_options)

  defp remember_username(conn, false, _username),
    do: delete_resp_cookie(conn, @remember_cookie, @remember_options)

  defp message(:invalid), do: "The username or password is not right."
  defp message(:inactive), do: "This account has been switched off. Ask your Admin."

  defp message(:temporary_expired),
    do: "This temporary password has been used or has expired. Ask your Admin for a new one."

  defp message({:locked, until}) do
    time = until |> LocalTime.to_local() |> Calendar.strftime("%H:%M")

    "Too many wrong passwords. This username is locked for 5 minutes, until #{time}."
  end
end
