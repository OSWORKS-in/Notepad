defmodule NotepadWeb.AccountLive do
  @moduledoc """
  The signed-in user's own account: who they are on top, then one tab at a
  time. Profile comes first: their photo, their names and how the name is
  shown, contact details and a short bio, with the password change (FR-05)
  under the photo. Then their recent sign-ins, the colour theme, and the
  app's version with the Terms and Privacy Policy. Admins also have
  Registration (`NotepadWeb.AccountLive.RegistrationPanel`). The tab is in
  the URL (`?tab=sign-ins`); the old `?tab=password` opens Profile.
  """
  use NotepadWeb, :live_view

  alias Notepad.{Accounts, Audit, Authz, LocalTime, Notes, Registration}
  alias NotepadWeb.AccountLive.RegistrationPanel

  @tabs [
    {"profile", "Profile", "hero-user-circle"},
    {"sign-ins", "Sign-ins", "hero-finger-print"},
    {"appearance", "Appearance", "hero-swatch"},
    {"registration", "Registration", "hero-key"},
    {"about", "About", "hero-information-circle"}
  ]

  # Registration is for Admins only (CR-B4).
  defp tabs(user) do
    if Authz.admin?(user), do: @tabs, else: Enum.reject(@tabs, &(elem(&1, 0) == "registration"))
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :tabs, tabs(assigns.current_user))

    ~H"""
    <Layouts.app
      flash={@flash}
      current_user={@current_user}
      reminder={@registration_reminder}
      verified={@recovery_verified}
      active={:account}
      title="Your account"
      wide
    >
      <div class="acct">
        <section id="account-header" class="acct-head">
          <.avatar id="account-avatar" user={@current_user} size="lg" class="acct-avatar" eager />
          <div class="min-w-0 flex-1">
            <div class="flex flex-wrap items-center gap-x-2.5 gap-y-1">
              <h2 id="account-name" class="acct-name">{display_name(@current_user)}</h2>
              <Layouts.verified_tick :if={@recovery_verified} id="account-verified" class="size-5" />
              <span
                :if={display_name(@current_user) != @current_user.username}
                id="account-username"
                class="acct-username"
              >
                @{@current_user.username}
              </span>
              <.tag :if={Authz.admin?(@current_user)} color="blue">
                <.icon name="hero-shield-check-mini" class="size-3.5" /> Admin
              </.tag>
              <.tag :if={not Authz.admin?(@current_user)}>User</.tag>
              <.tag color="green" dot>Active</.tag>
            </div>
            <p class="acct-role-text">
              {if Authz.admin?(@current_user),
                do: "You can see every note, manage users, read the activity log and make backups.",
                else: "You can see and change your own notes."}
            </p>
          </div>
          <dl class="acct-facts">
            <div id="fact-since">
              <dt>Member since</dt>
              <dd>{Calendar.strftime(LocalTime.to_local(@current_user.inserted_at), "%d %b %Y")}</dd>
            </div>
            <div id="fact-signed-in">
              <dt>Signed in</dt>
              <dd>{if @last_sign_in, do: LocalTime.friendly(@last_sign_in), else: "This session"}</dd>
            </div>
            <div id="fact-notes">
              <dt>Your notes</dt>
              <dd class="tabular">{@note_count}</dd>
            </div>
          </dl>
        </section>

        <nav class="acct-tabs" role="tablist" aria-label="Account">
          <.link
            :for={{id, label, icon} <- @tabs}
            patch={tab_path(id)}
            replace
            id={"account-tab-#{id}"}
            class="acct-tab"
            role="tab"
            aria-selected={to_string(@tab == id)}
            aria-controls="account-body"
          >
            <.icon name={icon} class="size-4" /> {label}
          </.link>
        </nav>

        <div id="account-body" class="acct-body" role="tabpanel">
          <%= case @tab do %>
            <% "profile" -> %>
              <div id="profile-panel" class="profile-grid">
                <section id="photo-card" class="profile-card" aria-labelledby="photo-title">
                  <header class="acct-section-head">
                    <h3 id="photo-title">Photo</h3>
                    <p>PNG, JPEG or WebP, up to 2 MB.</p>
                  </header>

                  <div class="profile-photo">
                    <img
                      :if={photo_path(@current_user)}
                      id="profile-photo-img"
                      src={photo_path(@current_user)}
                      alt="Your photo"
                      class="profile-photo-img"
                    />
                    <span
                      :if={!photo_path(@current_user)}
                      id="profile-photo-initial"
                      class={[
                        "profile-photo-initial",
                        "avatar-c#{:erlang.phash2(@current_user.username, 8)}"
                      ]}
                      aria-hidden="true"
                    >
                      {String.first(display_name(@current_user))}
                    </span>
                    <button
                      :if={photo_path(@current_user)}
                      type="button"
                      id="photo-remove"
                      class="profile-photo-remove"
                      phx-click="ask_remove_photo"
                      aria-label="Remove photo"
                      title="Remove photo"
                    >
                      <.icon name="hero-x-mark-mini" class="size-4" />
                    </button>
                    <div
                      :for={entry <- @uploads.photo.entries}
                      class="profile-photo-progress"
                      aria-live="polite"
                    >
                      <span style={"width: #{entry.progress}%"}></span>
                    </div>
                  </div>

                  <form
                    id="photo-form"
                    class="mt-3"
                    phx-change="photo_change"
                    phx-submit="photo_change"
                  >
                    <label
                      for={@uploads.photo.ref}
                      id="photo-upload"
                      class="btn btn-sm profile-upload"
                      phx-drop-target={@uploads.photo.ref}
                    >
                      <.icon name="hero-arrow-up-tray-mini" class="size-4" />
                      {if photo_path(@current_user), do: "Change photo", else: "Upload photo"}
                    </label>
                    <.live_file_input upload={@uploads.photo} class="sr-only" />
                  </form>
                  <p :if={@photo_error} id="photo-error" class="field-error mt-2">
                    <.icon name="hero-exclamation-circle-mini" class="size-4" /> {@photo_error}
                  </p>
                </section>

                <section
                  id="profile-info"
                  class="profile-card profile-main"
                  aria-labelledby="profile-title"
                >
                  <header class="acct-section-head">
                    <h3 id="profile-title">Profile information</h3>
                    <p>All optional. Kept on this computer only.</p>
                  </header>

                  <.form
                    for={@profile_form}
                    id="profile-form"
                    phx-change="validate_profile"
                    phx-submit="save_profile"
                  >
                    <h4 class="profile-group">Your details</h4>
                    <div class="profile-fields">
                      <.input
                        id="profile-username"
                        name="username_shown"
                        label="Username"
                        value={@current_user.username}
                        icon="hero-at-symbol"
                        readonly
                        disabled
                        hint="Used to sign in. Only your Admin can change it."
                      />
                      <.input
                        id="profile-role"
                        name="role_shown"
                        label="Role"
                        value={if Authz.admin?(@current_user), do: "Admin", else: "User"}
                        icon="hero-shield-check"
                        readonly
                        disabled
                      />
                      <.input
                        field={@profile_form[:first_name]}
                        label="First name"
                        maxlength="60"
                        autocomplete="given-name"
                      />
                      <.input
                        field={@profile_form[:last_name]}
                        label="Last name"
                        maxlength="60"
                        autocomplete="family-name"
                      />
                      <.input
                        field={@profile_form[:display_as]}
                        type="select"
                        label="Show my name as"
                        options={@name_options}
                        wrapper_class="profile-span"
                        hint={"Shown in the menu, on your notes and in history as “#{@name_preview}”."}
                      />
                    </div>

                    <h4 class="profile-group">About you</h4>
                    <.input
                      field={@profile_form[:bio]}
                      type="textarea"
                      label="Bio"
                      rows="4"
                      maxlength="500"
                      placeholder="A line or two about you and your work."
                    />
                    <p id="bio-count" class="profile-count tabular">{@bio_length} / 500</p>

                    <div class="form-actions profile-actions">
                      <.button
                        type="submit"
                        variant="primary"
                        icon="hero-check"
                        id="profile-save"
                        phx-disable-with="Saving…"
                      >
                        Save profile
                      </.button>
                    </div>
                  </.form>
                </section>

                <section id="password-panel" class="profile-card" aria-labelledby="password-title">
                  <header class="acct-section-head">
                    <h3 id="password-title">Change password</h3>
                    <p>You stay signed in after the change.</p>
                  </header>
                  <.form for={@form} id="password-form" phx-change="validate" phx-submit="save">
                    <.input
                      field={@form[:current_password]}
                      type="password"
                      label="Current password"
                      icon="hero-lock-closed"
                      value=""
                      autocomplete="current-password"
                      required
                    />
                    <.input
                      field={@form[:password]}
                      type="password"
                      label="New password"
                      icon="hero-key"
                      value=""
                      autocomplete="new-password"
                      required
                    />
                    <.input
                      field={@form[:password_confirmation]}
                      type="password"
                      label="Type the new password again"
                      icon="hero-key"
                      value=""
                      autocomplete="new-password"
                      required
                    />

                    <div id="password-strength" class="pw-meter" data-score={@strength.score}>
                      <div class="pw-meter-bars" aria-hidden="true">
                        <span :for={_ <- 1..4} class="pw-meter-bar"></span>
                      </div>
                      <span id="password-strength-label" class="pw-meter-label" aria-live="polite">
                        {@strength.label}
                      </span>
                    </div>

                    <ul id="password-checks" class="pw-checks">
                      <li
                        :for={{id, ok?, text} <- @checks}
                        id={"check-#{id}"}
                        class={["pw-check", ok? && "pw-check-ok"]}
                        data-ok={to_string(ok?)}
                      >
                        <.icon
                          name={if ok?, do: "hero-check-circle-mini", else: "hero-minus-circle-mini"}
                          class="size-4 shrink-0"
                        />
                        {text}
                      </li>
                    </ul>

                    <div class="form-actions">
                      <.button type="submit" variant="primary" icon="hero-check" id="password-save">
                        Change password
                      </.button>
                    </div>
                    <p id="password-forgot-help" class="mt-2 text-[12px] text-ink-3">
                      <%= cond do %>
                        <% @key_holder? -> %>
                          Forgotten it? Use the recovery key emailed to you: sign out, then
                          Forgot password? → Use recovery key.
                        <% @current_user.role == :admin -> %>
                          Forgotten it? Ask another Admin, or contact OSWORKS support.
                        <% true -> %>
                          Forgotten it? Your Admin can set a new one.
                      <% end %>
                    </p>
                  </.form>
                </section>
              </div>

              <.dialog
                :if={@confirm_photo_remove}
                id="photo-remove-dialog"
                title="Remove your photo?"
                on_close="cancel_remove_photo"
                tone="warn"
              >
                Your initial will be shown instead. You can add a photo again at any time.
                <:actions>
                  <.button phx-click="cancel_remove_photo" id="photo-remove-cancel">Keep it</.button>
                  <.button variant="danger" phx-click="remove_photo" id="photo-remove-confirm">
                    Remove
                  </.button>
                </:actions>
              </.dialog>
            <% "sign-ins" -> %>
              <section id="sign-ins" class="acct-section">
                <header class="acct-section-head">
                  <h3>Recent sign-ins</h3>
                  <p>On your account, newest first. Not you? Tell your Admin.</p>
                </header>
                <ol :if={@sign_ins != []} class="acct-signins">
                  <li :for={entry <- @sign_ins} id={"sign-in-#{entry.id}"} class="acct-signin">
                    <span class={[
                      "acct-signin-icon",
                      entry.action == "sign_in_failed" && "acct-signin-failed"
                    ]}>
                      <.icon
                        name={
                          if entry.action == "sign_in",
                            do: "hero-arrow-right-end-on-rectangle-mini",
                            else: "hero-exclamation-triangle-mini"
                        }
                        class="size-4"
                      />
                    </span>
                    <span class="min-w-0 flex-1 font-medium text-ink">{sign_in_text(entry)}</span>
                    <span class="acct-signin-time" title={LocalTime.format(entry.inserted_at)}>
                      {LocalTime.friendly(entry.inserted_at)}
                    </span>
                  </li>
                </ol>
                <p :if={@sign_ins == []} class="text-[13px] text-ink-3">
                  Nothing yet. Each time you sign in with your password it is listed here.
                </p>
              </section>
            <% "appearance" -> %>
              <section id="appearance" class="acct-section">
                <header class="acct-section-head">
                  <h3>Appearance</h3>
                  <p>Kept on this computer.</p>
                </header>
                <div class="theme-cards" role="group" aria-label="Colour theme">
                  <button
                    :for={
                      {choice, label} <- [
                        {"light", "Light"},
                        {"dark", "Dark"},
                        {"system", "Same as desktop"}
                      ]
                    }
                    type="button"
                    id={"appearance-#{choice}"}
                    class="theme-card"
                    data-choice={choice}
                    phx-click={JS.dispatch("notepad:set-theme", detail: %{theme: choice})}
                  >
                    <span class={["theme-thumb", "theme-thumb-#{choice}"]} aria-hidden="true">
                      <span class="theme-thumb-bar"></span>
                      <span class="theme-thumb-line"></span>
                      <span class="theme-thumb-line theme-thumb-line-short"></span>
                    </span>
                    <span class="theme-card-label">{label}</span>
                  </button>
                </div>
              </section>
            <% "registration" -> %>
              <RegistrationPanel.panel
                registration={@registration}
                reg_form={@reg_form}
                reg_email_form={@reg_email_form}
                reg_code_form={@reg_code_form}
                reg_error={@reg_error}
                reg_confirm_unregister={@reg_confirm_unregister}
                reg_welcome={@reg_welcome}
                reg_held_key={@reg_held_key}
                recovery_verified={@recovery_verified}
                reg_confirm_new_key={@reg_confirm_new_key}
              />
            <% "about" -> %>
              <section id="about" class="acct-section">
                <header class="acct-section-head">
                  <h3>About Notepad</h3>
                  <p>The version you are running, and the legal pages.</p>
                </header>
                <dl class="acct-about">
                  <div>
                    <dt>Version</dt>
                    <dd id="about-version" class="tabular">{Layouts.app_version()}</dd>
                  </div>
                  <div>
                    <dt>Made by</dt>
                    <dd>OSWORKS</dd>
                  </div>
                  <div>
                    <dt>Your data</dt>
                    <dd>Kept on this computer only</dd>
                  </div>
                </dl>
                <div class="mt-5 flex flex-wrap gap-2">
                  <.link href={~p"/terms"} id="about-terms" class="btn btn-sm">
                    <.icon name="hero-document-text" /> Terms of Service
                  </.link>
                  <.link href={~p"/privacy"} id="about-privacy" class="btn btn-sm">
                    <.icon name="hero-shield-check" /> Privacy Policy
                  </.link>
                </div>
              </section>
          <% end %>
        </div>
      </div>
    </Layouts.app>
    """
  end

  defp tab_path("profile"), do: ~p"/account"
  defp tab_path(tab), do: ~p"/account?#{[tab: tab]}"

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    sign_ins = Audit.own_recent_sign_ins(user, 5)

    {:ok,
     socket
     |> assign(:page_title, "Your account")
     |> assign(:sign_ins, sign_ins)
     |> assign(
       :last_sign_in,
       Enum.find_value(sign_ins, &(&1.action == "sign_in" && &1.inserted_at))
     )
     |> assign(:note_count, Notes.count_own(user))
     |> assign(:tab, "profile")
     |> assign(:photo_error, nil)
     |> assign(:confirm_photo_remove, false)
     |> allow_upload(:photo,
       accept: ~w(.png .jpg .jpeg .webp),
       max_entries: 1,
       max_file_size: Accounts.photo_max_bytes(),
       auto_upload: true,
       progress: &handle_progress/3
     )
     |> assign_password(blank_form(), %{})
     |> assign_profile(Accounts.change_profile(user))}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab_ids = Enum.map(tabs(socket.assigns.current_user), &elem(&1, 0))
    tab = if params["tab"] in tab_ids, do: params["tab"], else: "profile"

    # The forms start over each time the tab is shown: the password boxes
    # empty, so the strength meter and checks start over with them, and the
    # profile as saved.
    socket =
      if tab != socket.assigns.tab,
        do:
          socket
          |> assign_password(blank_form(), %{})
          |> assign_profile(Accounts.change_profile(socket.assigns.current_user))
          |> assign(:photo_error, nil),
        else: socket

    socket =
      if tab == "registration",
        do: RegistrationPanel.assign_panel(socket, params["welcome"] == "1"),
        else: socket

    {:noreply,
     socket
     |> assign(:tab, tab)
     |> assign(:key_holder?, Registration.key_holder?(socket.assigns.current_user))}
  end

  @impl true
  def handle_event("reg_" <> _ = event, params, socket) do
    if Authz.admin?(socket.assigns.current_user),
      do: RegistrationPanel.handle_event(event, params, socket),
      else: {:noreply, put_flash(socket, :error, "You are not allowed to do that.")}
  end

  def handle_event("validate", %{"user" => params}, socket) do
    changeset = Accounts.change_password(params)

    {:noreply, assign_password(socket, to_form(changeset, action: :validate), params)}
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
         |> assign_password(blank_form(), %{})}

      {:error, :wrong_password} ->
        form =
          Accounts.change_password(Map.put(attrs, "current_password", ""))
          |> Ecto.Changeset.add_error(:current_password, "is not right")
          |> Map.put(:action, :update)
          |> to_form()

        {:noreply, assign_password(socket, form, params)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_password(socket, to_form(changeset), params)}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "You are not allowed to do that.")}
    end
  end

  def handle_event("validate_profile", %{"user" => params}, socket) do
    changeset =
      socket.assigns.current_user
      |> Accounts.change_profile(params)
      |> Map.put(:action, :validate)

    {:noreply, assign_profile(socket, changeset)}
  end

  def handle_event("save_profile", %{"user" => params}, socket) do
    case Accounts.update_profile(socket.assigns.current_user, params) do
      {:ok, user} ->
        {:noreply,
         socket
         |> assign(:current_user, user)
         |> assign_profile(Accounts.change_profile(user))
         |> put_flash(:info, "Profile saved.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_profile(socket, changeset)}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "You are not allowed to do that.")}
    end
  end

  # A file was chosen: errors the browser can find (too big, wrong kind) are
  # shown at once; a good file is saved when it has finished uploading.
  def handle_event("photo_change", _params, socket) do
    case socket.assigns.uploads.photo.entries do
      [entry | _] ->
        case upload_errors(socket.assigns.uploads.photo, entry) do
          [] ->
            {:noreply, assign(socket, :photo_error, nil)}

          [error | _] ->
            {:noreply,
             socket
             |> cancel_upload(:photo, entry.ref)
             |> assign(:photo_error, photo_error_text(error))}
        end

      [] ->
        {:noreply, socket}
    end
  end

  def handle_event("ask_remove_photo", _params, socket),
    do: {:noreply, assign(socket, :confirm_photo_remove, true)}

  def handle_event("cancel_remove_photo", _params, socket),
    do: {:noreply, assign(socket, :confirm_photo_remove, false)}

  def handle_event("remove_photo", _params, socket) do
    case Accounts.delete_photo(socket.assigns.current_user) do
      {:ok, user} ->
        {:noreply,
         socket
         |> assign(:current_user, user)
         |> assign(:confirm_photo_remove, false)
         |> assign(:photo_error, nil)
         |> put_flash(:info, "Photo removed.")}

      {:error, :forbidden} ->
        {:noreply,
         socket
         |> assign(:confirm_photo_remove, false)
         |> put_flash(:error, "You are not allowed to do that.")}
    end
  end

  defp handle_progress(:photo, entry, socket) do
    if entry.done? do
      user = socket.assigns.current_user

      result =
        consume_uploaded_entry(socket, entry, fn %{path: path} ->
          {:ok, Accounts.put_photo(user, File.read!(path))}
        end)

      case result do
        {:ok, user} ->
          {:noreply,
           socket
           |> assign(:current_user, user)
           |> assign(:photo_error, nil)
           |> put_flash(:info, "Photo saved.")}

        {:error, :forbidden} ->
          {:noreply, assign(socket, :photo_error, "You are not allowed to do that.")}

        {:error, message} ->
          {:noreply, assign(socket, :photo_error, message)}
      end
    else
      {:noreply, socket}
    end
  end

  defp photo_error_text(:too_large), do: "The photo is larger than 2 MB. Choose a smaller one."
  defp photo_error_text(:not_accepted), do: "Only PNG, JPEG and WebP photos can be used."
  defp photo_error_text(:too_many_files), do: "Choose one photo."
  defp photo_error_text(_), do: "The photo could not be added. Please try again."

  defp assign_profile(socket, changeset) do
    user = socket.assigns.current_user
    first = Ecto.Changeset.get_field(changeset, :first_name)
    last = Ecto.Changeset.get_field(changeset, :last_name)
    full = Enum.join(Enum.reject([first, last], &is_nil/1), " ")
    shown = Ecto.Changeset.apply_changes(changeset)

    preview =
      if changeset.valid?, do: Accounts.display_name(shown), else: Accounts.display_name(user)

    socket
    |> assign(:profile_form, to_form(changeset))
    |> assign(:bio_length, String.length(Ecto.Changeset.get_field(changeset, :bio) || ""))
    |> assign(:name_preview, preview)
    |> assign(:name_options, [
      {"Username: #{user.username}", "username"},
      {"First name: #{first || "(add a first name)"}", "first"},
      {"First and last name: #{if full == "", do: "(add your name)", else: full}", "full"}
    ])
  end

  defp blank_form, do: to_form(Accounts.change_password())

  defp assign_password(socket, form, params) do
    password = to_string(params["password"] || "")
    confirmation = to_string(params["password_confirmation"] || "")

    socket
    |> assign(:form, form)
    |> assign(:strength, strength(password))
    |> assign(:checks, [
      {"length", String.length(password) >= 8, "At least 8 characters"},
      {"mix", mixed?(password), "Letters with numbers or symbols"},
      {"match", password != "" and password == confirmation, "Both new passwords match"}
    ])
  end

  @doc false
  # A rough guide for people, not a rule: only the 8-character minimum is enforced.
  def strength(""), do: %{score: 0, label: "Type a new password"}

  def strength(password) do
    length = String.length(password)

    score =
      if length < 8 do
        0
      else
        Enum.count([
          true,
          length >= 12,
          mixed?(password),
          (String.match?(password, ~r/\p{Lu}/u) and String.match?(password, ~r/\p{Ll}/u)) or
            length >= 16
        ])
      end

    %{
      score: score,
      label: Enum.at(["Too short", "Weak", "Fair", "Good", "Strong"], score)
    }
  end

  defp mixed?(password),
    do: String.match?(password, ~r/\p{L}/u) and String.match?(password, ~r/[^\p{L}\s]/u)

  defp sign_in_text(%{action: "sign_in"}), do: "Signed in"

  defp sign_in_text(%{details: %{"reason" => "locked"}}), do: "Blocked while locked"
  defp sign_in_text(%{details: %{"reason" => "now locked"}}), do: "Wrong password, now locked"
  defp sign_in_text(%{details: %{"reason" => "deactivated"}}), do: "Refused: account off"
  defp sign_in_text(_entry), do: "Wrong password"
end
