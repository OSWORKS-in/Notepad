defmodule NotepadWeb.AccountLive do
  @moduledoc """
  The signed-in user's own account: who they are on top, then one tab at a
  time, so the page never scrolls: changing the password (FR-05) with a
  strength check, their recent sign-ins, the colour theme, and the app's
  version with the Terms and Privacy Policy. The tab is in the URL
  (`?tab=sign-ins`).
  """
  use NotepadWeb, :live_view

  alias Notepad.{Accounts, Audit, Authz, LocalTime, Notes}

  @tabs [
    {"password", "Password", "hero-key"},
    {"sign-ins", "Sign-ins", "hero-finger-print"},
    {"appearance", "Appearance", "hero-swatch"},
    {"about", "About", "hero-information-circle"}
  ]
  @tab_ids Enum.map(@tabs, &elem(&1, 0))

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :tabs, @tabs)

    ~H"""
    <Layouts.app
      flash={@flash}
      current_user={@current_user}
      active={:account}
      title="Your account"
      wide
    >
      <div class="acct">
        <section id="account-header" class="acct-head">
          <.avatar name={@current_user.username} size="lg" class="acct-avatar" />
          <div class="min-w-0 flex-1">
            <div class="flex flex-wrap items-center gap-x-2.5 gap-y-1">
              <h2 id="account-name" class="acct-name">{@current_user.username}</h2>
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
            <% "password" -> %>
              <section id="password-panel" class="acct-section">
                <header class="acct-section-head">
                  <h3>Change password</h3>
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
                  <div class="acct-pw-pair">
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
                  </div>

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
                    <.button type="submit" variant="primary" icon="hero-check">
                      Change password
                    </.button>
                    <span class="text-[12px] text-ink-3">
                      Forgotten it? Your Admin can set a new one.
                    </span>
                  </div>
                </.form>
              </section>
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
                    <dd>OS Works</dd>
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

  defp tab_path("password"), do: ~p"/account"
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
     |> assign(:tab, "password")
     |> assign_password(blank_form(), %{})}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab = if params["tab"] in @tab_ids, do: params["tab"], else: "password"

    # The password boxes start empty each time the tab is shown, so the
    # strength meter and checks start over with them.
    socket =
      if tab != socket.assigns.tab,
        do: assign_password(socket, blank_form(), %{}),
        else: socket

    {:noreply, assign(socket, :tab, tab)}
  end

  @impl true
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
