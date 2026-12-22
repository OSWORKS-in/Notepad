defmodule NotepadWeb.Admin.UsersLive do
  @moduledoc """
  Admin: add users, switch accounts off and on, and give temporary passwords
  (FR-05, change request A and E2). A temporary password is shown once, in
  `#temp-password-panel`, and lives only in this socket until Done.
  All checks are in `Notepad.Accounts`; this screen only shows the results.
  """
  use NotepadWeb, :live_view

  on_mount {NotepadWeb.UserAuth, :admin_only}

  alias Notepad.{Accounts, Audit, LocalTime, Notes, Registration}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_user={@current_user}
      reminder={@registration_reminder}
      verified={@recovery_verified}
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

      <div id="users-summary" class="stat-row mb-2">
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

      <div
        :if={@stats.admins == 1}
        id="one-admin-warning"
        class="callout callout-warn mb-2 items-center"
      >
        <.icon name="hero-exclamation-triangle" class="callout-icon self-start" />
        <p class="min-w-0 flex-1">
          <span class="callout-title">Only one Admin can sign in.</span>
          An additional Admin can be added, so access can be restored if a password is forgotten
          and recovery fails.
        </p>
        <.button
          size="sm"
          icon="hero-shield-check"
          phx-click="new"
          phx-value-role="admin"
          id="add-second-admin"
        >
          Add an Admin
        </.button>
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
                <span class="flex min-w-0 items-center gap-1">
                  <span class={[
                    "truncate font-medium",
                    if(user.active, do: "text-ink", else: "text-ink-3")
                  ]}>
                    {display_name(user)}
                  </span>
                  <Layouts.verified_tick
                    :if={user.id == @key_holder_id and user.role == :admin}
                    id={"user-verified-#{user.id}"}
                  />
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
          <:col :let={{_id, user}} label="Status" class="w-[250px]">
            <span class="inline-flex flex-wrap items-center gap-1.5">
              <.tag :if={user.active} color="green" dot>Active</.tag>
              <.tag :if={!user.active} color="red" dot>Switched off</.tag>
              <.tag
                :if={user.must_change_password}
                color="yellow"
                id={"temp-tag-#{user.id}"}
                title="They must choose their own password at their next sign-in."
              >
                Temporary password
              </.tag>
            </span>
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
              :if={user.id != @current_user.id}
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

      <div class="callout callout-info mt-2">
        <.icon name="hero-information-circle" class="callout-icon" />
        <p>
          A switched-off user cannot sign in, but their notes stay. Users are never deleted, so the activity log keeps its meaning.
        </p>
      </div>

      <.sheet :if={@new_form} id="new-user-panel" title="Add a user" on_close="cancel_new">
        <:desc>
          You'll get a temporary password to give them. They choose their own when they first sign in.
        </:desc>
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

      <.dialog
        :if={@reset_user}
        id="reset-dialog"
        title={"Give #{@reset_user.username} a temporary password?"}
        on_close="cancel_reset"
        tone="warn"
        icon="hero-key"
      >
        Their current password stops working and they are signed out everywhere. When they sign in with the temporary password, they choose their own.
        <:actions>
          <.button phx-click="cancel_reset">Cancel</.button>
          <.button
            variant="primary"
            icon="hero-key"
            phx-click="reset"
            id={"confirm-reset-#{@reset_user.id}"}
          >
            Create temporary password
          </.button>
        </:actions>
      </.dialog>

      <.sheet
        :if={@temp}
        id="temp-password-panel"
        title={
          if @temp.created,
            do: "#{@temp.user.username} is added",
            else: "Temporary password for #{@temp.user.username}"
        }
        on_close="clear_temp"
      >
        <:desc>
          Give this to {@temp.user.username} in person. It works once, until {LocalTime.format(
            @temp.user.temporary_password_until
          )}. It won't be shown again.
        </:desc>
        <div class="temp-password">
          <code id="temp-password" class="temp-password-code" translate="no">{@temp.password}</code>
          <.button
            size="sm"
            icon="hero-clipboard-document"
            id="copy-temp-password"
            phx-hook=".CopyText"
            phx-update="ignore"
            data-copy={@temp.password}
          >
            <span data-label>Copy</span>
          </.button>
        </div>
        <ul class="temp-password-notes">
          <li>
            <.icon name="hero-arrow-right-end-on-rectangle" class="size-4" />
            They sign in with it, then choose their own password before anything else.
          </li>
          <li>
            <.icon name="hero-language" class="size-4" /> Capitals don't matter when they type it.
          </li>
          <li>
            <.icon name="hero-arrow-path" class="size-4" />
            Lost it? Use Password on their row to make a new one.
          </li>
        </ul>
        <script :type={Phoenix.LiveView.ColocatedHook} name=".CopyText">
          export default {
            mounted() {
              this.el.addEventListener("click", async () => {
                const text = this.el.dataset.copy
                try {
                  await navigator.clipboard.writeText(text)
                } catch (_e) {
                  const area = document.createElement("textarea")
                  area.value = text
                  area.setAttribute("readonly", "")
                  area.style.position = "fixed"
                  area.style.opacity = "0"
                  document.body.appendChild(area)
                  area.select()
                  document.execCommand("copy")
                  area.remove()
                }
                const label = this.el.querySelector("[data-label]")
                label.textContent = "Copied"
                clearTimeout(this.timer)
                this.timer = setTimeout(() => (label.textContent = "Copy"), 1500)
              })
            },
            destroyed() {
              clearTimeout(this.timer)
            }
          }
        </script>
        <:footer>
          <.button phx-click="clear_temp" variant="primary" id="temp-password-done">Done</.button>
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
       reset_user: nil,
       temp: nil,
       confirm_user: nil,
       query: "",
       search_form: to_form(%{"q" => ""}, as: :search),
       key_holder_id: key_holder_id()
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

  def handle_event("new", params, socket) do
    role = if params["role"] == "admin", do: "admin", else: "user"
    form = to_form(Accounts.change_added_user(%{"role" => role}))
    {:noreply, assign(socket, new_form: form, reset_user: nil, temp: nil)}
  end

  def handle_event("cancel_new", _params, socket), do: {:noreply, assign(socket, :new_form, nil)}

  def handle_event("validate_new", %{"user" => params}, socket) do
    form = params |> Accounts.change_added_user() |> to_form(action: :validate)
    {:noreply, assign(socket, :new_form, form)}
  end

  def handle_event("create", %{"user" => params}, socket) do
    attrs = Map.take(params, ["username", "role"])

    case Accounts.create_user(socket.assigns.current_user, attrs) do
      {:ok, user, temp} ->
        {:noreply,
         socket
         |> assign(new_form: nil, temp: %{user: user, password: temp, created: true})
         |> load_users()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :new_form, to_form(changeset))}

      {:error, :forbidden} ->
        {:noreply, forbidden(socket)}
    end
  end

  def handle_event("start_reset", %{"id" => id}, socket) do
    case find_user(socket, id) do
      nil -> {:noreply, socket}
      user -> {:noreply, assign(socket, reset_user: user, new_form: nil, temp: nil)}
    end
  end

  def handle_event("cancel_reset", _params, socket),
    do: {:noreply, assign(socket, :reset_user, nil)}

  def handle_event("reset", _params, socket) do
    %{current_user: actor, reset_user: target} = socket.assigns
    socket = assign(socket, :reset_user, nil)

    case target && Accounts.reset_password(actor, target.id) do
      {:ok, user, temp} ->
        {:noreply,
         socket
         |> assign(:temp, %{user: user, password: temp, created: false})
         |> load_users()}

      {:error, :self} ->
        {:noreply,
         put_flash(socket, :error, "Change your own password under Account → Password.")}

      {:error, :not_found} ->
        {:noreply, load_users(socket)}

      nil ->
        {:noreply, socket}

      {:error, _} ->
        {:noreply, forbidden(socket)}
    end
  end

  def handle_event("clear_temp", _params, socket), do: {:noreply, assign(socket, :temp, nil)}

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

  # The Admin whose recovery key works gets a tick by their name.
  defp key_holder_id do
    case Registration.get() do
      %{status: "verified", user_id: id} -> id
      _ -> nil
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
