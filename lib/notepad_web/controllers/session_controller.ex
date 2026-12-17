defmodule NotepadWeb.SessionController do
  @moduledoc "Sign in (FR-02, FR-03) and sign out (FR-04)."
  use NotepadWeb, :controller
  import Phoenix.Component, only: [to_form: 2]

  alias Notepad.{Accounts, LocalTime}
  alias NotepadWeb.UserAuth

  def new(conn, _params) do
    if Accounts.first_run?() do
      redirect(conn, to: ~p"/setup")
    else
      render(conn, :new, form: to_form(%{"username" => ""}, as: :session), error: nil)
    end
  end

  def create(conn, %{"session" => %{"username" => username, "password" => password}}) do
    case Accounts.authenticate(username, password) do
      {:ok, user} ->
        UserAuth.sign_in(conn, user)

      {:error, reason} ->
        conn
        |> put_status(:unprocessable_entity)
        |> render(:new,
          form: to_form(%{"username" => username}, as: :session),
          error: message(reason)
        )
    end
  end

  def create(conn, _params), do: redirect(conn, to: ~p"/login")

  def delete(conn, _params), do: UserAuth.sign_out(conn)

  defp message(:invalid), do: "The username or password is not right."
  defp message(:inactive), do: "This account has been switched off. Ask your Admin."

  defp message({:locked, until}) do
    time = until |> LocalTime.to_local() |> Calendar.strftime("%H:%M")

    "Too many wrong passwords. This username is locked for 5 minutes, until #{time}."
  end
end
