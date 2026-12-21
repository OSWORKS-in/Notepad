defmodule NotepadWeb.SetupController do
  @moduledoc "First start: create the first Admin (FR-01). Closed once any user exists."
  use NotepadWeb, :controller
  import Phoenix.Component, only: [to_form: 1, to_form: 2]

  alias Notepad.Accounts
  alias NotepadWeb.UserAuth

  plug :only_on_first_run

  def new(conn, _params) do
    render(conn, :new, form: to_form(Accounts.change_new_user()))
  end

  def create(conn, %{"user" => params}) do
    case Accounts.create_first_admin(
           Map.take(params, ["username", "password", "password_confirmation"])
         ) do
      {:ok, user} ->
        # The welcome offers registration before anything else (CR-B1).
        conn
        |> put_flash(:info, "Welcome! You are the Admin. Add the other people from Users.")
        |> UserAuth.sign_in(user, to: ~p"/account?#{[tab: "registration", welcome: "1"]}")

      {:error, :already_set_up} ->
        redirect(conn, to: ~p"/login")

      {:error, changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> render(:new, form: to_form(changeset, action: :insert))
    end
  end

  def create(conn, _params), do: redirect(conn, to: ~p"/setup")

  defp only_on_first_run(conn, _opts) do
    if Accounts.first_run?(), do: conn, else: conn |> redirect(to: ~p"/login") |> halt()
  end
end
