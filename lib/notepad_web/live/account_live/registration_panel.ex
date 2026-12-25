defmodule NotepadWeb.AccountLive.RegistrationPanel do
  @moduledoc """
  Account → Registration, for Admins (change request B and C).

  Not registered: what is sent and why, then email, business name and consent.
  Pending: the 6-digit code. Registered: who and when, Change email and
  Unregister. A recovery key whose email is not confirmed is shown once in
  `#recovery-key-panel` (CR-C4). After setup the tab opens with a welcome
  (`?welcome=1`, CR-B1) offering Register or Skip for now.

  `NotepadWeb.AccountLive` renders `panel/1` and passes every `reg_*` event to
  `handle_event/3`. All checks are in `Notepad.Registration`.
  """
  use NotepadWeb, :html

  import Phoenix.LiveView, only: [put_flash: 3, push_navigate: 2]

  alias Notepad.{LocalTime, Registration}

  @doc "The panel's assigns, fresh from the database."
  def assign_panel(socket, welcome? \\ false) do
    socket
    |> assign(:registration, Registration.get())
    |> assign(:recovery_verified, Registration.key_holder?(socket.assigns.current_user))
    |> assign(:reg_form, to_form(Registration.change_form(), as: :registration))
    |> assign(:reg_email_form, nil)
    |> assign(:reg_code_form, code_form())
    |> assign(:reg_error, nil)
    |> assign(:reg_confirm_unregister, false)
    |> assign(:reg_confirm_new_key, false)
    |> assign(:reg_welcome, welcome?)
    |> assign_new(:reg_held_key, fn -> nil end)
  end

  defp code_form, do: to_form(%{"code" => ""}, as: :verify)

  ## Events

  def handle_event("reg_validate", %{"registration" => params}, socket) do
    form = params |> Registration.change_form() |> to_form(action: :validate, as: :registration)
    {:noreply, assign(socket, :reg_form, form)}
  end

  def handle_event("reg_start", %{"registration" => params}, socket) do
    case Registration.start(socket.assigns.current_user, params) do
      {:ok, _record} ->
        {:noreply, socket |> assign_panel() |> put_flash(:info, "Code sent. Check your email.")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, :reg_form, to_form(cs, as: :registration))}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:reg_form, to_form(Registration.change_form(params), as: :registration))
         |> assign(:reg_error, error_text(reason))}
    end
  end

  def handle_event("reg_verify", %{"verify" => %{"code" => code}}, socket) do
    case Registration.verify(socket.assigns.current_user, code) do
      {:ok, record, held} ->
        email = Registration.mask(record.email)

        message =
          if held,
            do: "Registered. Save your recovery key now: its email is not confirmed yet.",
            else: "Done. Your recovery key is on its way to #{email}. Keep that email safe."

        {:noreply,
         socket
         |> assign(:reg_held_key, held)
         |> assign(:registration_reminder, false)
         |> assign_panel()
         |> put_flash(:info, message)}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:reg_code_form, code_form())
         |> assign(:reg_error, error_text(reason))}
    end
  end

  def handle_event("reg_resend", _params, socket) do
    case Registration.resend_code(socket.assigns.current_user) do
      :ok ->
        {:noreply,
         socket
         |> assign(:reg_error, nil)
         |> assign(:reg_code_form, code_form())
         |> put_flash(:info, "A new code is on its way.")}

      {:error, reason} ->
        {:noreply, assign(socket, :reg_error, error_text(reason))}
    end
  end

  def handle_event("reg_cancel", _params, socket) do
    Registration.cancel_pending(socket.assigns.current_user)
    {:noreply, assign_panel(socket)}
  end

  def handle_event("reg_change_email", _params, socket) do
    form = to_form(Registration.change_email_form(), as: :registration_email)
    {:noreply, socket |> assign(:reg_email_form, form) |> assign(:reg_error, nil)}
  end

  def handle_event("reg_close_email", _params, socket),
    do: {:noreply, socket |> assign(:reg_email_form, nil) |> assign(:reg_error, nil)}

  def handle_event("reg_validate_email", %{"registration_email" => params}, socket) do
    form =
      params
      |> Registration.change_email_form()
      |> to_form(action: :validate, as: :registration_email)

    {:noreply, assign(socket, :reg_email_form, form)}
  end

  def handle_event("reg_save_email", %{"registration_email" => params}, socket) do
    case Registration.change_email(socket.assigns.current_user, params) do
      {:ok, _record} ->
        {:noreply,
         socket
         |> assign_panel()
         |> put_flash(:info, "Code sent to the new address. Check that inbox.")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, :reg_email_form, to_form(cs, as: :registration_email))}

      {:error, reason} ->
        {:noreply, assign(socket, :reg_error, error_text(reason))}
    end
  end

  def handle_event("reg_ask_unregister", _params, socket),
    do: {:noreply, assign(socket, :reg_confirm_unregister, true)}

  def handle_event("reg_cancel_unregister", _params, socket),
    do: {:noreply, assign(socket, :reg_confirm_unregister, false)}

  def handle_event("reg_unregister", _params, socket) do
    case Registration.unregister(socket.assigns.current_user) do
      :ok ->
        {:noreply,
         socket
         |> assign_panel()
         |> put_flash(:info, "Unregistered. OSWORKS no longer has your details.")}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:reg_confirm_unregister, false)
         |> assign(:reg_error, error_text(reason))}
    end
  end

  def handle_event("reg_ask_new_key", _params, socket),
    do: {:noreply, assign(socket, :reg_confirm_new_key, true)}

  def handle_event("reg_cancel_new_key", _params, socket),
    do: {:noreply, assign(socket, :reg_confirm_new_key, false)}

  # One answer, one key: a second click that arrives after the first was handled
  # finds the question closed, and must not make another key.
  def handle_event("reg_new_key", _params, %{assigns: %{reg_confirm_new_key: false}} = socket),
    do: {:noreply, socket}

  def handle_event("reg_new_key", _params, socket) do
    case Registration.send_new_key(socket.assigns.current_user) do
      {:ok, held} ->
        email = Registration.mask(socket.assigns.registration.email)

        message =
          if held,
            do: "New recovery key made. Save it now: its email is not confirmed yet.",
            else:
              "A new recovery key is on its way to #{email}. The old key no longer works. " <>
                "Not there in a few minutes? Look in Junk or Spam."

        {:noreply,
         socket
         |> assign(:reg_held_key, held)
         |> assign_panel()
         |> put_flash(:info, message)}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:reg_confirm_new_key, false)
         |> assign(:reg_error, error_text(reason))}
    end
  end

  def handle_event("reg_key_done", _params, socket),
    do: {:noreply, assign(socket, :reg_held_key, nil)}

  # Skipping is not hiding: the reminder banner still shows (RT-13), with its
  # own Hide for 30 days.
  def handle_event("reg_skip", _params, socket) do
    {:noreply, push_navigate(socket, to: ~p"/")}
  end

  @doc false
  def error_text(:offline), do: "No internet connection. Try again later."
  def error_text(:forbidden), do: "Only an Admin can do that."
  def error_text(:already_registered), do: "This computer is already registered."
  def error_text(:code_expired), do: "This code has expired. Send a new code."
  def error_text({:wrong_code, 1}), do: "That code is not right. 1 try left."
  def error_text({:wrong_code, n}), do: "That code is not right. #{n} tries left."

  def error_text({:rate_limited, seconds}),
    do: "Too many tries. Try again in #{max(div(seconds + 59, 60), 1)} minutes."

  def error_text(:not_found), do: "There is nothing to confirm. Start again."

  def error_text(:bad_token),
    do: "OSWORKS did not recognise this computer. Contact OSWORKS support."

  def error_text(:invalid), do: "OSWORKS could not accept these details. Check the email address."
  def error_text(_), do: "The registration service is not answering. Try again later."

  ## Rendering

  attr :registration, :any, required: true
  attr :reg_form, :any, required: true
  attr :reg_email_form, :any, required: true
  attr :reg_code_form, :any, required: true
  attr :reg_error, :string, required: true
  attr :reg_confirm_unregister, :boolean, required: true
  attr :reg_confirm_new_key, :boolean, default: false
  attr :reg_welcome, :boolean, required: true
  attr :reg_held_key, :string, required: true
  attr :recovery_verified, :boolean, default: false, doc: "the signed-in Admin holds the key"

  def panel(assigns) do
    ~H"""
    <section id="registration" class="acct-section reg" aria-labelledby="registration-title">
      <div :if={@reg_welcome and is_nil(@registration)} id="registration-welcome" class="reg-welcome">
        <span class="reg-welcome-icon" aria-hidden="true"><.icon name="hero-sparkles" /></span>
        <div class="min-w-0 flex-1">
          <h3>OSNotepad is ready.</h3>
          <p>
            One more step is recommended: register, so that if you ever forget your password you
            can get back in by yourself, with a key sent to your email.
          </p>
        </div>
        <.button phx-click="reg_skip" id="registration-skip" variant="ghost">Skip for now</.button>
      </div>

      <header class="acct-section-head">
        <h3 id="registration-title">Registration</h3>
        <p>
          Optional. Registered Admins can recover their own access with a key sent to their email.
        </p>
      </header>

      <div :if={@reg_error} id="registration-error" class="callout callout-danger mb-4" role="alert">
        <.icon name="hero-exclamation-circle" class="callout-icon" />
        <p class="min-w-0 flex-1">{@reg_error}</p>
      </div>

      <%= cond do %>
        <% is_nil(@registration) -> %>
          <.register_form form={@reg_form} />
        <% @registration.status == "pending" -> %>
          <.code_step
            form={@reg_code_form}
            email={@registration.email}
            cancel_label="Use a different email"
          />
        <% true -> %>
          <.registered registration={@registration} key_holder={@recovery_verified} />
          <.code_step
            :if={@registration.pending_email}
            form={@reg_code_form}
            email={@registration.pending_email}
            cancel_label="Keep the current email"
          />
          <.email_form :if={@reg_email_form && !@registration.pending_email} form={@reg_email_form} />
      <% end %>

      <.dialog
        :if={@reg_confirm_unregister}
        id="unregister-dialog"
        title="Unregister this computer?"
        on_close="reg_cancel_unregister"
        tone="warn"
      >
        OSWORKS deletes your email address and business name, and your recovery key stops working
        at once. If you then forget your password, another Admin or OSWORKS support has to restore
        access.
        <:actions>
          <.button phx-click="reg_cancel_unregister" id="unregister-cancel">Stay registered</.button>
          <.button
            variant="danger"
            phx-click="reg_unregister"
            id="unregister-confirm"
            phx-disable-with="Unregistering…"
          >
            Unregister
          </.button>
        </:actions>
      </.dialog>

      <.dialog
        :if={@reg_confirm_new_key}
        id="new-key-dialog"
        title="Send a new recovery key?"
        on_close="reg_cancel_new_key"
      >
        OSNotepad makes a new key and emails it to {@registration && @registration.email}. The key
        you have now stops working at once. Use this when the key's email never came or was lost.
        <:actions>
          <.button phx-click="reg_cancel_new_key" id="new-key-cancel">Cancel</.button>
          <.button
            variant="primary"
            phx-click="reg_new_key"
            id="new-key-confirm"
            phx-disable-with="Sending…"
          >
            Send a new key
          </.button>
        </:actions>
      </.dialog>

      <.key_panel :if={@reg_held_key} key={@reg_held_key} />
    </section>
    """
  end

  attr :form, :any, required: true

  defp register_form(assigns) do
    ~H"""
    <div class="reg-grid">
      <.form
        for={@form}
        id="registration-form"
        class="reg-form"
        phx-change="reg_validate"
        phx-submit="reg_start"
      >
        <.input
          field={@form[:email]}
          type="email"
          label="Email address"
          icon="hero-envelope"
          autocomplete="email"
          maxlength="160"
          hint="Use the owner's own email, one that will still be read in years to come."
          required
        />
        <.input
          field={@form[:business_name]}
          label="Business name (optional)"
          icon="hero-building-storefront"
          autocomplete="organization"
          maxlength="100"
        />
        <.input
          field={@form[:consent]}
          type="checkbox"
          label="I agree that OSWORKS keeps these details, as the Privacy Policy says."
        />
        <p class="reg-legal">
          Read the <.link href={~p"/privacy"} id="registration-privacy">Privacy Policy</.link>
          and the <.link href={~p"/terms"} id="registration-terms">Terms of Service</.link>.
        </p>
        <div class="form-actions">
          <.button
            type="submit"
            variant="primary"
            icon="hero-paper-airplane"
            id="registration-submit"
            phx-disable-with="Sending code…"
          >
            Register
          </.button>
        </div>
      </.form>

      <aside id="registration-privacy-note" class="reg-note">
        <h4><.icon name="hero-shield-check" class="size-4" /> What is sent</h4>
        <ul>
          <li>Your email address and business name, to OSWORKS.</li>
          <li>Which app and version this is, and a random number for this computer.</li>
          <li>Nothing else: no notes, no users, no passwords.</li>
        </ul>
        <h4><.icon name="hero-key" class="size-4" /> What you get</h4>
        <ul>
          <li>A 6-digit code now, to prove the email is yours.</li>
          <li>Then a recovery key by email. Keep that email safe.</li>
          <li>Forgot your password? Sign in → Forgot password? → Use recovery key.</li>
        </ul>
      </aside>
    </div>
    """
  end

  attr :form, :any, required: true
  attr :email, :string, required: true
  attr :cancel_label, :string, required: true

  defp code_step(assigns) do
    ~H"""
    <div id="registration-verify" class="reg-verify">
      <p class="reg-verify-text">
        <.icon name="hero-envelope-open" class="size-5" />
        <span>
          We sent a 6-digit code to <strong id="registration-code-email">{@email}</strong>.
          It works for 10 minutes.
        </span>
      </p>
      <.form for={@form} id="verify-form" class="reg-code-form" phx-submit="reg_verify">
        <.input
          field={@form[:code]}
          label="Code"
          inputmode="numeric"
          autocomplete="one-time-code"
          maxlength="7"
          placeholder="123456"
          class="input reg-code-input tabular"
          required
        />
        <.button
          type="submit"
          variant="primary"
          icon="hero-check"
          id="verify-submit"
          phx-disable-with="Checking…"
        >
          Confirm
        </.button>
      </.form>
      <div class="reg-verify-actions">
        <.button size="sm" variant="ghost" phx-click="reg_resend" id="registration-resend">
          <.icon name="hero-arrow-path-mini" class="size-4" /> Send a new code
        </.button>
        <.button size="sm" variant="ghost" phx-click="reg_cancel" id="registration-cancel">
          {@cancel_label}
        </.button>
      </div>
    </div>
    """
  end

  attr :registration, :any, required: true
  attr :key_holder, :boolean, default: false

  defp registered(assigns) do
    ~H"""
    <div class="reg-grid">
      <div id="registration-done" class="reg-card">
        <div class="reg-card-head">
          <span class="reg-done-icon" aria-hidden="true"><.icon name="hero-check-badge-solid" /></span>
          <div class="min-w-0 flex-1">
            <p class="reg-done-title">Registered with OSWORKS</p>
            <p class="reg-done-text">
              Recovery is on for <strong>{@registration.user.username}</strong>.
            </p>
          </div>
          <.tag color="green" dot>Registered</.tag>
        </div>

        <dl class="reg-facts">
          <div>
            <dt><.icon name="hero-envelope" class="size-4" /> Email</dt>
            <dd id="registration-email">{@registration.email}</dd>
          </div>
          <div>
            <dt><.icon name="hero-user-circle" class="size-4" /> Recovers</dt>
            <dd id="registration-user">{@registration.user.username}</dd>
          </div>
          <div :if={@registration.business_name}>
            <dt><.icon name="hero-building-storefront" class="size-4" /> Business</dt>
            <dd id="registration-business">{@registration.business_name}</dd>
          </div>
          <div>
            <dt><.icon name="hero-calendar-days" class="size-4" /> Since</dt>
            <dd id="registration-since">{LocalTime.format(@registration.registered_at)}</dd>
          </div>
        </dl>

        <div :if={!@registration.pending_email} class="reg-card-foot">
          <.button
            size="sm"
            icon="hero-envelope"
            phx-click="reg_change_email"
            id="registration-change"
          >
            Change email
          </.button>
          <.button
            :if={@key_holder}
            size="sm"
            icon="hero-key"
            phx-click="reg_ask_new_key"
            id="registration-new-key"
            title="For when the key's email never came or was lost"
          >
            Send a new recovery key
          </.button>
          <.button
            size="sm"
            variant="danger-ghost"
            icon="hero-x-circle"
            phx-click="reg_ask_unregister"
            id="registration-remove"
          >
            Unregister
          </.button>
        </div>
      </div>

      <aside id="registration-how" class="reg-note">
        <h4><.icon name="hero-lifebuoy" class="size-4" /> How recovery works</h4>
        <ol class="reg-steps">
          <li>
            <span>1</span>
            <p>On the sign-in screen, choose <strong>Forgot password?</strong></p>
          </li>
          <li>
            <span>2</span>
            <p>Choose <strong>Use recovery key</strong>.</p>
          </li>
          <li>
            <span>3</span>
            <p>Type the key from your email, then choose a new password.</p>
          </li>
        </ol>
        <p class="reg-note-foot">
          <.icon name="hero-arrow-path" class="size-4" />
          A new key is emailed after every use. Keep that email safe.
        </p>
      </aside>
    </div>
    """
  end

  attr :form, :any, required: true

  defp email_form(assigns) do
    ~H"""
    <.form
      for={@form}
      id="registration-email-form"
      class="reg-form mt-5"
      phx-change="reg_validate_email"
      phx-submit="reg_save_email"
    >
      <.input
        field={@form[:email]}
        type="email"
        label="New email address"
        icon="hero-envelope"
        autocomplete="email"
        maxlength="160"
        hint="We send a code there. Your recovery key changes once it is confirmed."
        required
      />
      <div class="form-actions">
        <.button phx-click="reg_close_email" type="button" id="registration-email-cancel">
          Cancel
        </.button>
        <.button
          type="submit"
          variant="primary"
          icon="hero-paper-airplane"
          id="registration-email-submit"
          phx-disable-with="Sending code…"
        >
          Send code
        </.button>
      </div>
    </.form>
    """
  end

  attr :key, :string, required: true

  @doc "The recovery key, shown once (also used by the recovery pages)."
  def key_panel(assigns) do
    ~H"""
    <.sheet id="recovery-key-panel" title="Your recovery key" on_close="reg_key_done">
      <:desc>
        Its email is not confirmed yet. It may still arrive; if it can't be sent now, OSNotepad
        tries again by itself. Save the key now as well: it won't be shown again.
      </:desc>
      <.key_box key={@key} />
      <:footer>
        <.button phx-click="reg_key_done" variant="primary" id="recovery-key-done">
          I have saved it
        </.button>
      </:footer>
    </.sheet>
    """
  end

  attr :key, :string, required: true
  attr :copy, :boolean, default: true, doc: "false on pages without LiveView (no hook runs)"

  @doc "The key in large type with a Copy button."
  def key_box(assigns) do
    ~H"""
    <div class="temp-password">
      <code id="recovery-key" class="temp-password-code" translate="no">{@key}</code>
      <.button
        :if={@copy}
        size="sm"
        icon="hero-clipboard-document"
        id="copy-recovery-key"
        phx-hook=".CopyKey"
        phx-update="ignore"
        data-copy={@key}
      >
        <span data-label>Copy</span>
      </.button>
    </div>
    <ul class="temp-password-notes">
      <li>
        <.icon name="hero-lock-closed" class="size-4" />
        Keep it somewhere safe, away from this computer: on paper, or in a password manager.
      </li>
      <li>
        <.icon name="hero-arrow-right-end-on-rectangle" class="size-4" />
        Forgot your password? Sign in → Forgot password? → Use recovery key.
      </li>
      <li>
        <.icon name="hero-arrow-path" class="size-4" /> Each key works once; using it makes a new one.
      </li>
    </ul>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".CopyKey">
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
    """
  end
end
