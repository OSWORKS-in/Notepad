defmodule NotepadWeb.Admin.UsersLive do
  @moduledoc """
  Admin: add users, switch accounts off and on, and set new passwords (FR-05).
  All checks are in `Notepad.Accounts`; this screen only shows the results.
  """
  use NotepadWeb, :live_view

  alias Notepad.{Accounts, LocalTime}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_user={@current_user}
      active={:users}
      title="Users"
      count={"#{@user_count} active"}
    >
      <:actions>
        <.button variant="primary" icon="hero-user-plus" phx-click="new" id="add-user">
          Add user
        </.button>
      </:actions>

      <.table id="users" rows={@streams.users}>
        <:col :let={{_id, user}} label="User" icon="hero-user">
          <span class="inline-flex items-center gap-2">
            <.avatar name={user.username} size="sm" />
            <span class="font-medium text-ink">{user.username}</span>
            <span :if={user.id == @current_user.id} class="text-ink-4">(you)</span>
          </span>
        </:col>
        <:col :let={{_id, user}} label="Role">
          <.tag :if={user.role == :admin} color="blue">Admin</.tag>
          <.tag :if={user.role == :user}>User</.tag>
        </:col>
        <:col :let={{_id, user}} label="Status">
          <.tag :if={user.active} color="green" dot>Active</.tag>
          <.tag :if={!user.active} color="red" dot>Switched off</.tag>
        </:col>
        <:col :let={{_id, user}} label="Added" class="cell-muted whitespace-nowrap">
          {LocalTime.format(user.inserted_at)}
        </:col>
        <:action :let={{_id, user}}>
          <.button
            size="sm"
            variant="ghost"
            icon="hero-key"
            phx-click="start_reset"
            phx-value-id={user.id}
            id={"reset-#{user.id}"}
          >
            Password
          </.button>
          <.button
            :if={user.active and user.id != @current_user.id}
            size="sm"
            variant="danger-ghost"
            icon="hero-no-symbol"
            phx-click="ask_deactivate"
            phx-value-id={user.id}
            id={"off-#{user.id}"}
          >
            Switch off
          </.button>
          <.button
            :if={!user.active}
            size="sm"
            variant="ghost"
            icon="hero-arrow-path"
            phx-click="activate"
            phx-value-id={user.id}
            id={"on-#{user.id}"}
          >
            Switch on
          </.button>
        </:action>
      </.table>

      <div class="callout callout-info mt-4">
        <.icon name="hero-information-circle" class="callout-icon" />
        <p>
          A switched-off user cannot sign in, but their notes stay. Users are never deleted, so the activity log keeps its meaning.
        </p>
      </div>

      <.sheet :if={@new_form} id="new-user-panel" title="Add a user" on_close="cancel_new">
        <:desc>They can sign in on this computer as soon as you add them.</:desc>
        <.form
          for={@new_form}
          id="new-user-form"
          phx-change="validate_new"
          phx-submit="create"
        >
          <.input
            field={@new_form[:username]}
            label="Username"
            hint="3 to 32 letters or numbers"
            autocomplete="off"
            spellcheck="false"
            required
          />
          <.input
            field={@new_form[:role]}
            type="select"
            label="Role"
            options={[
              {"User: sees only their own notes", "user"},
              {"Admin: sees everything", "admin"}
            ]}
          />
          <.input
            field={@new_form[:password]}
            type="password"
            label="Password"
            hint="At least 8 characters. Tell the person in private."
            value=""
            autocomplete="new-password"
            required
          />
          <.input
            field={@new_form[:password_confirmation]}
            type="password"
            label="Type the password again"
            value=""
            autocomplete="new-password"
            required
          />
        </.form>
        <:footer>
          <.button phx-click="cancel_new" variant="ghost">Cancel</.button>
          <.button
            type="submit"
            form="new-user-form"
            variant="primary"
            icon="hero-user-plus"
          >
            Add user
          </.button>
        </:footer>
      </.sheet>

      <.sheet
        :if={@reset_form}
        id="reset-panel"
        title={"New password for #{@reset_user.username}"}
        on_close="cancel_reset"
      >
        <:desc>They will be signed out everywhere and must use the new password.</:desc>
        <.form
          for={@reset_form}
          id="reset-form"
          phx-change="validate_reset"
          phx-submit="reset"
        >
          <.input
            field={@reset_form[:password]}
            type="password"
            label="New password"
            hint="At least 8 characters."
            value=""
            autocomplete="new-password"
            required
          />
          <.input
            field={@reset_form[:password_confirmation]}
            type="password"
            label="Type it again"
            value=""
            autocomplete="new-password"
            required
          />
        </.form>
        <:footer>
          <.button phx-click="cancel_reset" variant="ghost">Cancel</.button>
          <.button
            type="submit"
            form="reset-form"
            variant="primary"
            icon="hero-key"
          >
            Set password
          </.button>
        </:footer>
      </.sheet>

      <.dialog
        :if={@confirm_user}
        id="off-dialog"
        title={"Switch off #{@confirm_user.username}?"}
        on_close="cancel_confirm"
        icon="hero-no-symbol"
      >
        They are signed out now and cannot sign in until you switch them on again. Their notes stay.
        <:actions>
          <.button phx-click="cancel_confirm">Cancel</.button>
          <.button
            variant="danger"
            phx-click="deactivate"
            phx-value-id={@confirm_user.id}
            id={"confirm-off-#{@confirm_user.id}"}
          >
            Switch off
          </.button>
        </:actions>
      </.dialog>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Users",
       new_form: nil,
       reset_form: nil,
       reset_user: nil,
       confirm_user: nil
     )
     |> load_users()}
  end

  @impl true
  def handle_event("new", _params, socket) do
    form = to_form(Accounts.change_new_user(%{"role" => "user"}))
    {:noreply, assign(socket, new_form: form, reset_form: nil)}
  end

  def handle_event("cancel_new", _params, socket), do: {:noreply, assign(socket, :new_form, nil)}

  def handle_event("validate_new", %{"user" => params}, socket) do
    form = params |> Accounts.change_new_user() |> to_form(action: :validate)
    {:noreply, assign(socket, :new_form, form)}
  end

  def handle_event("create", %{"user" => params}, socket) do
    attrs = Map.take(params, ["username", "role", "password", "password_confirmation"])

    case Accounts.create_user(socket.assigns.current_user, attrs) do
      {:ok, user} ->
        {:noreply,
         socket
         |> put_flash(:info, "Added #{user.username}. They can sign in now.")
         |> assign(:new_form, nil)
         |> load_users()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :new_form, to_form(changeset))}

      {:error, :forbidden} ->
        {:noreply, forbidden(socket)}
    end
  end

  def handle_event("start_reset", %{"id" => id}, socket) do
    case find_user(socket, id) do
      nil ->
        {:noreply, socket}

      user ->
        {:noreply,
         assign(socket,
           reset_user: user,
           reset_form: to_form(Accounts.change_password()),
           new_form: nil
         )}
    end
  end

  def handle_event("cancel_reset", _params, socket),
    do: {:noreply, assign(socket, reset_form: nil, reset_user: nil)}

  def handle_event("validate_reset", %{"user" => params}, socket) do
    {:noreply,
     assign(
       socket,
       :reset_form,
       params |> Accounts.change_password() |> to_form(action: :validate)
     )}
  end

  def handle_event("reset", %{"user" => params}, socket) do
    attrs = Map.take(params, ["password", "password_confirmation"])

    case Accounts.reset_password(socket.assigns.current_user, socket.assigns.reset_user.id, attrs) do
      {:ok, user} ->
        {:noreply,
         socket
         |> put_flash(:info, "New password set for #{user.username}.")
         |> assign(reset_form: nil, reset_user: nil)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :reset_form, to_form(changeset))}

      {:error, _} ->
        {:noreply, forbidden(socket)}
    end
  end

  def handle_event("ask_deactivate", %{"id" => id}, socket) do
    {:noreply, assign(socket, :confirm_user, find_user(socket, id))}
  end

  def handle_event("cancel_confirm", _params, socket) do
    {:noreply, assign(socket, :confirm_user, nil)}
  end

  def handle_event("deactivate", %{"id" => id}, socket), do: set_active(socket, id, false)
  def handle_event("activate", %{"id" => id}, socket), do: set_active(socket, id, true)

  defp set_active(socket, id, active?) do
    socket = assign(socket, :confirm_user, nil)

    case Accounts.set_active(socket.assigns.current_user, to_int(id), active?) do
      {:ok, user} ->
        message =
          if active?,
            do: "#{user.username} can sign in again.",
            else: "#{user.username} is switched off and has been signed out."

        {:noreply, socket |> put_flash(:info, message) |> load_users()}

      {:error, :self} ->
        {:noreply,
         socket |> put_flash(:error, "You cannot switch off your own account.") |> load_users()}

      {:error, _} ->
        {:noreply, socket |> forbidden() |> load_users()}
    end
  end

  defp load_users(socket) do
    case Accounts.list_users(socket.assigns.current_user) do
      {:ok, users} ->
        socket
        |> assign(:users, users)
        |> assign(:user_count, Enum.count(users, & &1.active))
        |> stream(:users, users, reset: true)

      {:error, :forbidden} ->
        forbidden(socket)
    end
  end

  defp find_user(socket, id) do
    id = to_int(id)
    Enum.find(socket.assigns[:users] || [], &(&1.id == id))
  end

  defp forbidden(socket) do
    socket |> put_flash(:error, "That is for Admins only.") |> push_navigate(to: ~p"/")
  end

  defp to_int(id) do
    case Integer.parse(to_string(id)) do
      {int, ""} -> int
      _ -> nil
    end
  end
end
