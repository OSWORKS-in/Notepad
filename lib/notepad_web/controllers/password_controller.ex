defmodule NotepadWeb.PasswordController do
  @moduledoc """
  "Choose your password", after signing in with a temporary password (change
  request CR-A3, CR-A4). The router lets only such a user in
  (`NotepadWeb.UserAuth.require_pending_password/2`), and every other page
  sends them back here until they have chosen.
  """
  use NotepadWeb, :controller
  import Phoenix.Component, only: [to_form: 2]

  alias Notepad.Accounts

  def new(conn, _params) do
    render(conn, :new, form: to_form(Accounts.change_password(), as: :user))
  end

  def create(conn, %{"user" => params}) do
    attrs = Map.take(params, ["password", "password_confirmation"])

    case Accounts.set_password_after_reset(conn.assigns.current_user, attrs) do
      {:ok, _user} ->
        conn
        |> put_flash(:info, "Your password is set. Use it from now on.")
        |> redirect(to: ~p"/")

      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> render(:new, form: to_form(changeset, as: :user))

      {:error, :forbidden} ->
        redirect(conn, to: ~p"/")
    end
  end

  def create(conn, _params), do: redirect(conn, to: ~p"/choose-password")
end
