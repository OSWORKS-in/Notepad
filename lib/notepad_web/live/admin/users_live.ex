defmodule NotepadWeb.Admin.UsersLive do
  @moduledoc """
  Admin: add users, switch accounts off and on, and set new passwords (FR-05).
  All checks are in `Notepad.Accounts`; this screen only shows the results.
  """
  use NotepadWeb, :live_view

  alias Notepad.{Accounts, Audit, LocalTime, Notes}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_user={@current_user}
      active={:users}
      title="Users"
      count={"#{@user_count} active"}
      wide
    >
      <:actions>
        <.button variant="primary" icon="hero-user-plus" phx-click="new" id="add-user">
          Add user
        </.button>
      </:actions>

      <div id="users-summary" class="stat-row mb-3">
        <.stat_tile id="stat-admins" icon="hero-shield-check" label="Admins">
          {@stats.admins}
          <:sub>See every note and manage users</:sub>
        </.stat_tile>
        <.stat_tile id="stat-users" icon="hero-user" label="Users">
          {@stats.users}
          <:sub>See only their own notes</:sub>
        </.stat_tile>
        <.stat_tile
          id="stat-off"
          icon="hero-no-symbol"
          label="Switched off"
          tone={if @stats.off > 0, do: "warn", else: "brand"}
        >
          {@stats.off}
          <:sub>Cannot sign in; their notes stay</:sub>
        </.stat_tile>
      </div>

      <section class="card overflow-hidden">
        <div class="viewbar-row items-center!">
          <.form
            for={@search_form}
            id="users-search-form"
            phx-change="search"
            phx-submit="search"
            class="w-full max-w-72"
          >
            <div class="relative">
              <.icon
                name="hero-magnifying-glass-micro"
                class="pointer-events-none absolute top-1/2 left-2.5 z-1 size-3.5 -translate-y-1/2 text-ink-4"
              />
              <.input
                field={@search_form[:q]}
                id="users-search"
                type="search"
                placeholder="Search by username"
                autocomplete="off"
                spellcheck="false"
                phx-debounce="150"
                class="input pl-8"
              />
            </div>
          </.form>
          <p id="users-shown" class="ml-auto text-[12px] text-ink-3 tabular">
            <%= if @query == "" do %>
              {@total} {if @total == 1, do: "user", else: "users"}
            <% else %>
              {@shown} of {@total} shown
            <% end %>
          </p>
        </div>

        <.table id="users" rows={@streams.users}>
          <:col :let={{_id, user}} label="User">
            <span class="inline-flex items-center gap-2.5">
              <.avatar user={user} />
              <span class="min-w-0">
                <span class={[
                  "block truncate font-medium",
                  if(user.active, do: "text-ink", else: "text-ink-3")
                ]}>
                  {display_name(user)}
                </span>
                <span
                  :if={display_name(user) != user.username}
                  class="block truncate text-[12px] text-ink-3"
                >
                  {user.username}
                </span>
              </span>
              <span :if={user.id == @current_user.id} class="text-[12px] text-ink-4">(you)</span>
            </span>
          </:col>
          <:col :let={{_id, user}} label="Role" class="w-[110px]">
            <.tag :if={user.role == :admin} color="blue">Admin</.tag>
            <.tag :if={user.role == :user}>User</.tag>
          </:col>
          <:col :let={{_id, user}} label="Status" class="w-[140px]">
            <.tag :if={user.active} color="green" dot>Active</.tag>
            <.tag :if={!user.active} color="red" dot>Switched off</.tag>
          </:col>
          <:col :let={{_id, user}} label="Notes" class="w-[90px] cell-num">
            {Map.get(@note_counts, user.id, 0)}
          </:col>
          <:col :let={{_id, user}} label="Last sign-in" class="w-[180px] cell-muted">
            <%= case Map.get(@last_sign_ins, user.id) do %>
              <% nil -> %>
                <span class="text-ink-4">Never</span>
              <% at -> %>
                <span title={LocalTime.format(at)}>{LocalTime.friendly(at)}</span>
            <% end %>
          </:col>
          <:col :let={{_id, user}} label="Added" class="w-[180px] cell-muted">
            <span title={LocalTime.format(user.inserted_at)}>
              {LocalTime.friendly(user.inserted_at)}
            </span>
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
          <:empty>
            <.empty_state icon="hero-magnifying-glass" title="No users match">
              No username contains “{@query}”.
            </.empty_state>
          </:empty>
        </.table>
      </section>

      <div class="callout callout-info mt-3">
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
       confirm_user: nil,
       query: "",
       search_form: to_form(%{"q" => ""}, as: :search)
     )
     |> load_users()}
  end

  @impl true
  def handle_event("search", %{"search" => %{"q" => q}}, socket) do
    {:noreply,
     socket
     |> assign(query: String.trim(q), search_form: to_form(%{"q" => q}, as: :search))
     |> show_users()}
  end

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
    actor = socket.assigns.current_user

    with {:ok, users} <- Accounts.list_users(actor),
         {:ok, note_counts} <- Notes.count_by_owner(actor),
         {:ok, last_sign_ins} <- Audit.last_sign_ins(actor) do
      socket
      |> assign(
        users: users,
        user_count: Enum.count(users, & &1.active),
        total: length(users),
        note_counts: note_counts,
        last_sign_ins: last_sign_ins,
        stats: %{
          admins: Enum.count(users, &(&1.active and &1.role == :admin)),
          users: Enum.count(users, &(&1.active and &1.role == :user)),
          off: Enum.count(users, &(not &1.active))
        }
      )
      |> show_users()
    else
      {:error, :forbidden} -> forbidden(socket)
    end
  end

  # Streams the users whose name contains the search text.
  defp show_users(socket) do
    q = String.downcase(socket.assigns.query)

    shown =
      if q == "",
        do: socket.assigns.users,
        else:
          Enum.filter(socket.assigns.users, &String.contains?(String.downcase(&1.username), q))

    socket
    |> assign(:shown, length(shown))
    |> stream(:users, shown, reset: true)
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
