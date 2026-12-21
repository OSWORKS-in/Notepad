defmodule NotepadWeb.UserAuth do
  @moduledoc """
  Signing in and out, and the checks that every page and live screen runs.

  The session cookie holds a random token; the session itself lives in the
  database (`Notepad.Accounts`), so signing out, deactivating a user or a
  restore ends it everywhere at once. Live screens re-check the session on
  every action and every 30 seconds, so an idle screen signs itself out after
  15 minutes (FR-04) even if the window sends nothing.

  A user signed in with a temporary password (`must_change_password`) reaches
  only "Choose your password", sign-out and the legal pages until they choose
  their own (change request CR-A3). Every page and live screen checks it here,
  on the server, so a typed address or a forged request cannot get past it.
  """

  use NotepadWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias Notepad.{Accounts, Authz, Registration}
  alias NotepadWeb.DesktopGuard

  @token_key "user_token"
  @check_every_ms 30_000

  @idle_message "You were signed out after 15 minutes without activity."

  ## Controller helpers

  @doc """
  Starts a session for `user` and goes to the notes list, or to "Choose your
  password" after a temporary password. `to:` goes elsewhere instead (the
  welcome after setup).

  An Admin's sign-in also sends a recovery key still owed by email (CR-C4).
  """
  def sign_in(conn, user, opts \\ []) do
    to = if user.must_change_password, do: home_path(user), else: opts[:to] || home_path(user)

    conn
    |> start_session(user)
    |> redirect(to: to)
  end

  @doc """
  Starts a session for `user` without going anywhere: for a page that must be
  shown once right after it (the recovery key, CR-C4).
  """
  def start_session(conn, user) do
    if Authz.admin?(user) and Registration.outbox?() do
      Task.Supervisor.start_child(Notepad.TaskSupervisor, &Registration.flush_outbox/0)
    end

    token = Accounts.create_session(user)
    window = get_session(conn, DesktopGuard.session_key())

    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> put_session(DesktopGuard.session_key(), window)
    |> put_session(@token_key, token)
    |> put_session(:live_socket_id, Accounts.live_socket_id(token))
    |> forget_panel()
  end

  defp home_path(%{must_change_password: true}), do: ~p"/choose-password"
  defp home_path(_user), do: ~p"/"

  @doc "Ends the session, closes its live screens and goes to the sign-in page."
  def sign_out(conn) do
    token = get_session(conn, @token_key)
    if user = conn.assigns[:current_user], do: Notepad.Audit.log(user, "sign_out")
    Accounts.delete_session(token)
    window = get_session(conn, DesktopGuard.session_key())

    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> put_session(DesktopGuard.session_key(), window)
    |> forget_panel()
    |> redirect(to: ~p"/login")
  end

  # The note side panel starts closed at every sign-in: drop the choice the
  # last user made (the session copy is already gone with clear_session).
  defp forget_panel(conn), do: delete_resp_cookie(conn, "np_panel")

  ## Plugs

  @doc "Loads the signed-in user, if any, into `:current_user`."
  def fetch_current_user(conn, _opts) do
    token = get_session(conn, @token_key)

    case token && Accounts.session_user(token, touch: true) do
      {:ok, user} ->
        conn |> assign(:current_user, user) |> assign(:session_token, token)

      {:error, :expired} ->
        conn
        |> delete_session(@token_key)
        |> put_flash(:info, @idle_message)
        |> assign(:current_user, nil)

      _ ->
        conn |> delete_session(@token_key) |> assign(:current_user, nil)
    end
  end

  @doc """
  Sends visitors who are not signed in to set-up or sign-in, and a user who
  still has to choose a password to "Choose your password".
  """
  def require_user(conn, _opts) do
    cond do
      must_change?(conn.assigns[:current_user]) ->
        conn |> redirect(to: ~p"/choose-password") |> halt()

      conn.assigns[:current_user] ->
        conn

      Accounts.first_run?() ->
        conn |> redirect(to: ~p"/setup") |> halt()

      true ->
        conn |> redirect(to: ~p"/login") |> halt()
    end
  end

  @doc """
  Lets through only a signed-in user who still has to choose a password, for
  the "Choose your password" page.
  """
  def require_pending_password(conn, _opts) do
    case conn.assigns[:current_user] do
      %{must_change_password: true} -> conn
      nil -> conn |> redirect(to: ~p"/login") |> halt()
      _user -> conn |> redirect(to: ~p"/") |> halt()
    end
  end

  defp must_change?(%{must_change_password: true}), do: true
  defp must_change?(_user), do: false

  @doc "Sends signed-in users away from the sign-in and set-up pages."
  def redirect_if_signed_in(conn, _opts) do
    if conn.assigns[:current_user], do: conn |> redirect(to: ~p"/") |> halt(), else: conn
  end

  ## LiveView

  @doc """
  `on_mount` checks for live screens.

    * `:require_user` - a signed-in, active user from the app's own window.
    * `:require_admin` - the same, and an Admin.
  """
  def on_mount(:require_user, _params, session, socket) do
    with true <- DesktopGuard.window_session?(session),
         token when is_binary(token) <- session[@token_key],
         {:ok, user} <- Accounts.session_user(token, touch: true),
         false <- must_change?(user) do
      socket =
        socket
        |> Phoenix.Component.assign(current_user: user, session_token: token)
        |> Phoenix.LiveView.attach_hook(:session_check, :handle_event, &check_on_event/3)
        |> Phoenix.LiveView.attach_hook(:idle_check, :handle_info, &check_on_timer/2)

      if Phoenix.LiveView.connected?(socket), do: schedule_check()
      {:cont, socket}
    else
      {:error, :expired} -> {:halt, to_login(socket, @idle_message)}
      true -> {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/choose-password")}
      _ -> {:halt, to_login(socket, nil)}
    end
  end

  def on_mount(:require_admin, params, session, socket) do
    case on_mount(:require_user, params, session, socket) do
      {:cont, socket} ->
        if Authz.admin?(socket.assigns.current_user) do
          {:cont, socket}
        else
          {:halt,
           socket
           |> Phoenix.LiveView.put_flash(:error, "That page is for Admins only.")
           |> Phoenix.LiveView.redirect(to: ~p"/")}
        end

      halt ->
        halt
    end
  end

  # Every action re-checks the session; "activity" (sent by the IdleTimer hook
  # while the user types, scrolls or moves the mouse) only keeps it alive.
  defp check_on_event(event, _params, socket) do
    case Accounts.session_user(socket.assigns.session_token, touch: true) do
      {:ok, user} when event == "activity" ->
        {:halt, Phoenix.Component.assign(socket, :current_user, user)}

      {:ok, user} ->
        {:cont, Phoenix.Component.assign(socket, :current_user, user)}

      {:error, :expired} ->
        {:halt, to_login(socket, @idle_message)}

      {:error, _} ->
        {:halt, to_login(socket, "Your session has ended. Please sign in again.")}
    end
  end

  defp check_on_timer(:session_check, socket) do
    case Accounts.session_user(socket.assigns.session_token) do
      {:ok, _user} ->
        schedule_check()
        {:halt, socket}

      {:error, :expired} ->
        {:halt, to_login(socket, @idle_message)}

      {:error, _} ->
        {:halt, to_login(socket, "Your session has ended. Please sign in again.")}
    end
  end

  defp check_on_timer(_message, socket), do: {:cont, socket}

  defp schedule_check, do: Process.send_after(self(), :session_check, @check_every_ms)

  defp to_login(socket, nil), do: Phoenix.LiveView.redirect(socket, to: ~p"/login")

  defp to_login(socket, message) do
    socket
    |> Phoenix.LiveView.put_flash(:info, message)
    |> Phoenix.LiveView.redirect(to: ~p"/login")
  end
end
