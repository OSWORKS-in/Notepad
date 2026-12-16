defmodule NotepadWeb.AccountLive do
  @moduledoc "The signed-in user's own account: change password (FR-05)."
  use NotepadWeb, :live_view

  alias Notepad.{Accounts, Authz, LocalTime}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={:account} title="Your account">
      <div class="grid max-w-3xl gap-4 md:grid-cols-[15rem_1fr]">
        <section class="card h-fit">
          <div class="card-body flex flex-col items-center py-6 text-center">
            <.avatar name={@current_user.username} size="lg" />
            <p class="mt-3 text-[15px] font-semibold text-ink">{@current_user.username}</p>
            <div class="mt-1.5">
              <.tag :if={Authz.admin?(@current_user)} color="blue">Admin</.tag>
              <.tag :if={not Authz.admin?(@current_user)}>User</.tag>
            </div>
          </div>
          <dl class="dl border-t border-line-soft px-4 py-3">
            <dt>Created</dt>
            <dd>{LocalTime.format(@current_user.inserted_at)}</dd>
          </dl>
        </section>

        <.card id="password-panel" icon="hero-key" title="Change password">
          <:desc>You stay signed in here after the change.</:desc>
          <.form for={@form} id="password-form" phx-change="validate" phx-submit="save">
            <.input
              field={@form[:current_password]}
              type="password"
              label="Current password"
              value=""
              autocomplete="current-password"
              required
            />
            <.input
              field={@form[:password]}
              type="password"
              label="New password"
              hint="At least 8 characters."
              value=""
              autocomplete="new-password"
              required
            />
            <.input
              field={@form[:password_confirmation]}
              type="password"
              label="Type the new password again"
              value=""
              autocomplete="new-password"
              required
            />
            <div class="form-actions">
              <.button type="submit" variant="primary" icon="hero-check">
                Change password
              </.button>
            </div>
          </.form>
        </.card>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Your account") |> assign(:form, blank_form())}
  end

  @impl true
  def handle_event("validate", %{"user" => params}, socket) do
    changeset = Accounts.change_password(params)

    {:noreply, assign(socket, :form, to_form(changeset, action: :validate))}
  end

  def handle_event("save", %{"user" => params}, socket) do
    attrs = Map.take(params, ["password", "password_confirmation"])

    case Accounts.change_own_password(
           socket.assigns.current_user,
           params["current_password"],
           attrs
         ) do
      {:ok, _user} ->
        {:noreply,
         socket
         |> put_flash(:info, "Your password has been changed.")
         |> assign(:form, blank_form())}

      {:error, :wrong_password} ->
        form =
          Accounts.change_password(Map.put(attrs, "current_password", ""))
          |> Ecto.Changeset.add_error(:current_password, "is not right")
          |> Map.put(:action, :update)
          |> to_form()

        {:noreply, assign(socket, :form, form)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "You are not allowed to do that.")}
    end
  end

  defp blank_form, do: to_form(Accounts.change_password())
end
