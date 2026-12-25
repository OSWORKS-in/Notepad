defmodule NotepadWeb.RecoveryController do
  @moduledoc """
  A registered Admin's own way back in (change request CR-C3 to CR-C6):
  Forgot password? → Use recovery key → choose a new password → signed in.

  A right key leaves a marker in the session for 10 minutes; only then is the
  new-password page open. Nothing changes until the new password is saved
  (`Notepad.Registration.finish_recovery/2`). When the new key's email
  is not confirmed it is shown here once, right after sign-in (CR-C4).
  """
  use NotepadWeb, :controller
  import Phoenix.Component, only: [to_form: 2]

  alias Notepad.Registration
  alias NotepadWeb.UserAuth

  @marker :recovery
  @marker_seconds 600

  def new(conn, _params) do
    if Registration.registered?(),
      do: render_key(conn, nil),
      else: not_registered(conn)
  end

  def create(conn, %{"recovery" => %{"key" => key}}) do
    case Registration.check_key(key) do
      {:ok, user} ->
        until = System.system_time(:second) + @marker_seconds

        conn
        |> put_session(@marker, %{"user_id" => user.id, "until" => until})
        |> redirect(to: ~p"/recover/password")

      {:error, :invalid} ->
        conn
        |> put_status(:unprocessable_entity)
        |> render_key("That key is not right. Check it against the email and try again.")

      {:error, {:locked, until}} ->
        minutes = max(div(DateTime.diff(until, DateTime.utc_now()) + 59, 60), 1)

        conn
        |> put_status(:too_many_requests)
        |> render_key("Too many tries. Try again in #{minutes} minutes.")

      {:error, :not_registered} ->
        not_registered(conn)
    end
  end

  def create(conn, _params), do: redirect(conn, to: ~p"/recover")

  def edit(conn, _params) do
    case marked_user(conn) do
      nil -> expired(conn)
      _user -> render(conn, :password, form: password_form())
    end
  end

  def update(conn, %{"user" => params}) do
    with %{} = user <- marked_user(conn),
         {:ok, user, held} <- Registration.finish_recovery(user, params) do
      conn = delete_session(conn, @marker)

      if held do
        conn
        |> UserAuth.start_session(user)
        |> render(:key, key: held)
      else
        email = Registration.masked_email()

        conn
        |> put_flash(
          :info,
          "Your password is set. A new recovery key is on its way to #{email}; the one you used no longer works."
        )
        |> UserAuth.sign_in(user)
      end
    else
      nil ->
        expired(conn)

      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> render(:password, form: to_form(changeset, as: :user))

      {:error, :not_registered} ->
        conn |> delete_session(@marker) |> not_registered()
    end
  end

  def update(conn, _params), do: redirect(conn, to: ~p"/recover/password")

  defp render_key(conn, error),
    do: render(conn, :new, form: to_form(%{"key" => ""}, as: :recovery), error: error)

  defp password_form, do: to_form(Registration.change_password(), as: :user)

  defp marked_user(conn) do
    with %{"user_id" => id, "until" => until} <- get_session(conn, @marker),
         true <- until > System.system_time(:second) do
      Notepad.Repo.get(Notepad.Accounts.User, id)
    else
      _ -> nil
    end
  end

  defp expired(conn) do
    conn
    |> delete_session(@marker)
    |> put_flash(:error, "Type your recovery key first. It is good for 10 minutes.")
    |> redirect(to: ~p"/recover")
  end

  defp not_registered(conn) do
    conn
    |> put_flash(:error, "This computer is not registered, so there is no recovery key.")
    |> redirect(to: ~p"/forgot-password")
  end
end
