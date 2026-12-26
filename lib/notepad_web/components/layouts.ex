defmodule NotepadWeb.Layouts do
  @moduledoc """
  Page layouts: `app/1` for signed-in screens (one bar at the top with the
  pages, the open page's buttons and the account menu, then the page) and
  `auth/1` for the sign-in and set-up pages.

  Signing out is in the account menu, so on every screen (FR-04), and asks first.
  """
  use NotepadWeb, :html

  alias Notepad.Authz

  embed_templates "layouts/*"

  @doc """
  The layout of every signed-in screen.

  ## Examples

      <Layouts.app flash={@flash} current_user={@current_user} active={:users} title="Users">
        <:actions><.button>Add user</.button></:actions>
        <p>Content</p>
      </Layouts.app>
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :current_user, :map, required: true, doc: "the signed-in user"
  attr :active, :atom, default: nil, doc: "the open page: its tab is highlighted"

  attr :title, :string,
    default: "OSNotepad",
    doc: "the page's title, for screen readers (on screen the tab says it)"

  attr :wide, :boolean, default: false, doc: "let the page use the full width"
  attr :bare, :boolean, default: false, doc: "no page padding (the notes panes)"

  attr :reminder, :boolean,
    default: false,
    doc: "show the reminder to register (`NotepadWeb.RegistrationReminder`)"

  attr :verified, :boolean,
    default: false,
    doc: "the signed-in Admin is registered and can recover with a key (a tick by the name)"

  slot :actions, doc: "the page's own buttons, in the top bar before the account"
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <div id="idle-timer" phx-hook=".IdleTimer" class="hidden"></div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".IdleTimer">
      // Tells the server, at most once a minute, that someone is using the window,
      // so a session that is being read but not changed does not time out (FR-04).
      //
      // A mousemove counts only when the pointer really moved. When Xfce's screen
      // locker takes over the display, WebKit sends the page a mousemove at the
      // pointer's old position; counting it would restart the 15 minutes.
      export default {
        mounted() {
          this.last = Date.now()
          this.onActivity = (e) => {
            if (e.type === "mousemove") {
              const moved = this.x !== undefined && (e.screenX !== this.x || e.screenY !== this.y)
              this.x = e.screenX
              this.y = e.screenY
              if (!moved) return
            }
            const now = Date.now()
            if (now - this.last > 60000) {
              this.last = now
              this.pushEvent("activity", {})
            }
          }
          for (const type of ["keydown", "mousemove", "mousedown", "wheel", "touchstart", "scroll"]) {
            window.addEventListener(type, this.onActivity, {passive: true, capture: true})
          }
        },
        destroyed() {
          for (const type of ["keydown", "mousemove", "mousedown", "wheel", "touchstart", "scroll"]) {
            window.removeEventListener(type, this.onActivity, {capture: true})
          }
        }
      }
    </script>

    <div id="app-shell" class="app-shell">
      <header id="topbar" class="topbar">
        <.link navigate={~p"/"} id="brand" class="topbar-brand">
          <.app_logo id="brand-logo" class="app-logo size-7" />
          <.brand_name />
        </.link>

        <nav id="main-nav" class="topbar-nav" aria-label="Main">
          <.nav_tab navigate={~p"/"} active={@active == :notes} id="nav-notes">
            {if Authz.admin?(@current_user), do: "Notes", else: "My notes"}
          </.nav_tab>
          <%= if Authz.admin?(@current_user) do %>
            <.nav_tab navigate={~p"/admin/users"} active={@active == :users} id="nav-users">
              Users
            </.nav_tab>
            <.nav_tab navigate={~p"/admin/activity"} active={@active == :activity} id="nav-activity">
              Activity
            </.nav_tab>
            <.nav_tab navigate={~p"/admin/backup"} active={@active == :backup} id="nav-backup">
              Backup
            </.nav_tab>
          <% end %>
        </nav>

        <div :if={@actions != []} class="topbar-actions">{render_slot(@actions)}</div>

        <div
          id="account-area"
          class={["topbar-account", @verified && "is-verified"]}
          phx-click-away={close_menu("account-menu")}
          phx-window-keydown={close_menu("account-menu")}
          phx-key="Escape"
        >
          <button
            type="button"
            id="account-menu-toggle"
            class={["account-chip", @active == :account && "is-current"]}
            aria-label={"Account menu, #{display_name(@current_user)}"}
            aria-haspopup="menu"
            aria-expanded="false"
            aria-controls="account-menu"
            phx-click={toggle_menu("account-menu")}
            phx-keydown={leave_menu("account-menu")}
            phx-key="Escape"
          >
            <.avatar id="nav-account-avatar" user={@current_user} eager />
            <span id="nav-account-name" class="account-chip-name">
              {display_name(@current_user)}
            </span>
            <.icon name="hero-chevron-down-mini" class="account-chip-arrow" />
          </button>
          <%!-- Over the button, not in it: it has its own click. --%>
          <.verified_tick :if={@verified} id="nav-account-verified" class="account-chip-tick" />

          <div id="account-menu" class="menu-pop">
            <p class="menu-pop-head">
              <span class="block truncate font-medium text-ink">{display_name(@current_user)}</span>
              {if Authz.admin?(@current_user), do: "Admin", else: "User"}
            </p>
            <div role="menu" aria-labelledby="account-menu-toggle">
              <.link
                navigate={~p"/account"}
                id="nav-account"
                class="menu-pop-item"
                role="menuitem"
                aria-current={@active == :account && "page"}
                phx-keydown={leave_menu("account-menu")}
                phx-key="Escape"
              >
                <.icon name="hero-user-circle-mini" class="size-4 text-ink-3" /> Account
              </.link>
              <button
                type="button"
                id="sign-out"
                class="menu-pop-item"
                role="menuitem"
                aria-haspopup="dialog"
                phx-click={leave_menu("account-menu") |> show_sign_out()}
                phx-keydown={leave_menu("account-menu")}
                phx-key="Escape"
              >
                <.icon name="hero-arrow-right-start-on-rectangle-mini" class="size-4 text-ink-3" />
                Sign out
              </button>
            </div>
          </div>
        </div>
      </header>

      <%!-- Shown and hidden in the browser only, so every screen gets it without its own events.
           Fixed, so the wrapper takes no room in the shell. --%>
      <div id="sign-out-modal" class="fixed inset-0 z-[70] hidden">
        <.dialog
          id="sign-out-dialog"
          title="Sign out of OSNotepad?"
          tone="warn"
          icon="hero-arrow-right-start-on-rectangle"
          on_close={hide_sign_out_modal()}
        >
          You will need your username and password to come back in.
          <:actions>
            <.button id="sign-out-cancel" phx-click={hide_sign_out()}>Cancel</.button>
            <.link
              href={~p"/logout"}
              method="delete"
              id="sign-out-confirm"
              class="btn btn-primary"
            >
              Sign out
            </.link>
          </:actions>
        </.dialog>
      </div>

      <div :if={@reminder} id="registration-reminder" class="reg-banner" role="note">
        <.icon name="hero-key" class="size-4" />
        <p class="min-w-0 flex-1">
          <strong>Register to recover on your own, any time.</strong>
          Forgot your password? A registered Admin gets back in with a key sent to their email.
        </p>
        <.button
          size="sm"
          variant="primary"
          navigate={~p"/account?tab=registration"}
          id="registration-reminder-open"
        >
          Register
        </.button>
        <.button
          size="sm"
          variant="ghost"
          phx-click="hide_registration_reminder"
          id="registration-reminder-hide"
        >
          Hide for 30 days
        </.button>
      </div>

      <main id="main" class="panel">
        <h1 id="page-title" class="sr-only">{@title}</h1>
        <%= if @bare do %>
          {render_slot(@inner_block)}
        <% else %>
          <div class={["page", @wide && "max-w-none"]}>
            {render_slot(@inner_block)}
          </div>
        <% end %>
      </main>
    </div>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  True when `user` is the one with the tick: the Admin with the id from
  `Notepad.Registration.key_holder_id/0`. False when there is no such Admin,
  and for a missing user.
  """
  def verified?(%{id: id, role: :admin}, id) when not is_nil(id), do: true
  def verified?(_user, _key_holder_id), do: false

  attr :id, :string, required: true
  attr :class, :string, default: nil

  @doc """
  The blue tick by a registered Admin's name (change request C). Pointing at
  it, or clicking it, shows "Verified". In the top bar it lies over the account
  button, so a click on it shows the tip instead of opening the menu.
  """
  def verified_tick(assigns) do
    ~H"""
    <span
      id={@id}
      class={["verified-tick", @class]}
      role="button"
      tabindex="0"
      aria-label="Verified"
      aria-describedby={"#{@id}-tip"}
      phx-hook=".VerifiedTick"
      phx-update="ignore"
    >
      <.icon name="hero-check-badge-solid" />
      <span id={"#{@id}-tip"} class="verified-tip" role="tooltip">Verified</span>
    </span>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".VerifiedTick">
      export default {
        mounted() {
          const toggle = e => {
            e.preventDefault()
            e.stopPropagation()
            this.show(!this.el.hasAttribute("data-open"))
          }
          this.el.addEventListener("click", toggle)
          this.el.addEventListener("keydown", e => {
            if (e.key === "Enter" || e.key === " ") toggle(e)
            else if (e.key === "Escape") this.show(false)
          })
          this.away = e => { if (!this.el.contains(e.target)) this.show(false) }
          document.addEventListener("click", this.away)
        },
        show(open) {
          clearTimeout(this.timer)
          this.el.toggleAttribute("data-open", open)
          if (open) this.timer = setTimeout(() => this.show(false), 2500)
        },
        destroyed() {
          clearTimeout(this.timer)
          document.removeEventListener("click", this.away)
        }
      }
    </script>
    """
  end

  @doc """
  The same tick inside a link, such as a row of the notes list: a click on it
  opens the link, and Tab does not stop at it.
  """
  def verified_mark(assigns) do
    ~H"""
    <span class="verified-tick is-plain" title="Verified">
      <.icon name="hero-check-badge-solid" />
      <span class="sr-only">(verified)</span>
    </span>
    """
  end

  attr :navigate, :string, required: true
  attr :active, :boolean, default: false
  attr :id, :string, required: true
  slot :inner_block, required: true

  defp nav_tab(assigns) do
    ~H"""
    <.link navigate={@navigate} id={@id} aria-current={@active && "page"} class="nav-tab">
      {render_slot(@inner_block)}
    </.link>
    """
  end

  @doc """
  Opens or closes a menu of the top bar (`.menu-pop`) in the browser. The menu
  has the id `id`, and its button `id` with `-toggle` at the end.
  """
  def toggle_menu(id) do
    JS.toggle_class("is-open", to: "##{id}")
    |> JS.toggle_attribute({"aria-expanded", "true", "false"}, to: "##{id}-toggle")
  end

  @doc "Closes a menu of the top bar, if it is open."
  def close_menu(id) do
    JS.remove_class("is-open", to: "##{id}")
    |> JS.set_attribute({"aria-expanded", "false"}, to: "##{id}-toggle")
  end

  @doc "Closes a menu of the top bar from the keyboard (Esc): the focus goes back to its button."
  def leave_menu(id), do: id |> close_menu() |> JS.focus(to: "##{id}-toggle")

  @doc """
  OSNotepad's logo: the same blue document tile as the desktop icon
  (`src-tauri/icons/icon.svg`), cropped to the tile. `id` keeps the gradient's
  id unique when the logo is on a page more than once.
  """
  attr :id, :string, required: true
  attr :class, :any, default: nil

  def app_logo(assigns) do
    ~H"""
    <svg
      id={@id}
      class={@class}
      viewBox="64 64 896 896"
      xmlns="http://www.w3.org/2000/svg"
      role="img"
      aria-label="OSNotepad"
    >
      <defs>
        <linearGradient id={"#{@id}-bg"} x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" stop-color="#3d63d8" />
          <stop offset="1" stop-color="#2a45a8" />
        </linearGradient>
      </defs>
      <rect x="64" y="64" width="896" height="896" rx="200" fill={"url(##{@id}-bg)"} />
      <path
        d="M300 220h300l140 140v420a24 24 0 0 1-24 24H300a24 24 0 0 1-24-24V244a24 24 0 0 1 24-24z"
        fill="#ffffff"
      />
      <path d="M600 220v116a24 24 0 0 0 24 24h116z" fill="#c9d5fb" />
      <rect x="352" y="460" width="320" height="36" rx="18" fill="#2a45a8" />
      <rect x="352" y="560" width="320" height="36" rx="18" fill="#9db0ee" />
      <rect x="352" y="660" width="200" height="36" rx="18" fill="#9db0ee" />
    </svg>
    """
  end

  @doc """
  The layout of the sign-in and set-up pages: the brand at the top left, one
  left-aligned column in the middle, and the version at the bottom. The
  colour theme is chosen on the Account page.
  """
  attr :flash, :map, required: true
  attr :title, :string, required: true
  attr :subtitle, :string, default: nil
  slot :inner_block, required: true

  def auth(assigns) do
    ~H"""
    <div class="auth-shell">
      <header class="auth-top">
        <span id="auth-brand" class="auth-brand">
          <.app_logo id="auth-logo" class="app-logo size-7" />
          <.brand_name />
        </span>
      </header>

      <main class="auth-main">
        <div class="auth-col">
          <div class="auth-head">
            <h1 class="auth-title">{@title}</h1>
            <p :if={@subtitle} class="auth-subtitle">{@subtitle}</p>
          </div>
          {render_slot(@inner_block)}
        </div>
      </main>

      <footer class="auth-foot">
        <span id="app-version">v{app_version()}</span>
      </footer>
    </div>
    <.flash_group flash={@flash} />
    """
  end

  @doc """
  The reading layout of the Terms of Service and Privacy Policy pages, open
  to everyone, signed in or not.

  A plain document: the title and date, the lead text (the inner block), then
  one numbered `section` per part, each a heading and its text. No cards or
  icons, so it reads and prints like a letter.
  """
  attr :flash, :map, required: true
  attr :title, :string, required: true
  attr :effective, :string, required: true, doc: "the date the text applies from"
  attr :updated, :string, required: true, doc: "the month it was last changed"

  attr :back, :string,
    required: true,
    doc: "where the Back button at the top goes"

  attr :back_label, :string, required: true, doc: "its words, e.g. Back to OSNotepad"

  slot :inner_block, required: true, doc: "the lead text, shown before the sections"

  slot :section, required: true, doc: "one numbered part of the document" do
    attr :id, :string, required: true
    attr :title, :string, required: true
  end

  def doc(assigns) do
    assigns =
      assigns
      |> assign(:numbered, Enum.with_index(assigns.section, 1))
      |> assign(:other, other_doc(assigns.title))
      |> assign(:year, NaiveDateTime.local_now().year)

    ~H"""
    <div class="doc-shell">
      <header class="doc-top">
        <div class="doc-top-inner">
          <span class="doc-brand">
            <.app_logo id="doc-logo" class="app-logo size-6" />
            <.brand_name />
          </span>
          <.button href={@back} id="doc-top-back" size="sm" icon="hero-arrow-left">
            {@back_label}
          </.button>
        </div>
      </header>

      <main id="doc" class="doc-article">
        <h1>{@title}</h1>
        <p class="doc-updated">
          Effective {@effective}. <span aria-hidden="true">·</span> Last updated: {@updated}
        </p>

        <div class="doc-prose doc-intro">{render_slot(@inner_block)}</div>

        <section
          :for={{section, n} <- @numbered}
          id={section.id}
          class="doc-section doc-prose"
          aria-labelledby={"#{section.id}-title"}
        >
          <h2 id={"#{section.id}-title"}>{n}. {section.title}</h2>
          {render_slot(section)}
        </section>
      </main>

      <footer id="doc-footer" class="doc-footer">
        <div class="doc-footer-inner">
          <p>© {@year} OSNotepad by osworks.in. All rights reserved.</p>
          <nav class="doc-footer-links" aria-label="More">
            <.link href={elem(@other, 0)} id="doc-other">{elem(@other, 1)}</.link>
          </nav>
        </div>
      </footer>
    </div>
    <.flash_group flash={@flash} />
    """
  end

  defp other_doc("Privacy Policy"), do: {~p"/terms", "Terms of Service"}
  defp other_doc(_), do: {~p"/privacy", "Privacy Policy"}

  # The menu closes first with its focus back on the account button: focus on a
  # menu item would be lost when the item hides, and the dialog would not get it.
  defp show_sign_out(js) do
    js
    |> JS.show(to: "#sign-out-modal")
    |> JS.focus_first(to: "#sign-out-dialog-actions")
  end

  # Esc and the backdrop only hide it (Esc fires on every screen, so it must not
  # move focus); Cancel also puts focus back on the account button.
  defp hide_sign_out do
    hide_sign_out_modal()
    |> JS.focus(to: "#account-menu-toggle")
  end

  defp hide_sign_out_modal, do: JS.hide(to: "#sign-out-modal")

  @doc """
  The app's name with its maker underneath: "OSNotepad" over "By osworks.in".
  Used wherever the brand is shown (the top bar, sign-in, Terms and Privacy).
  """
  def brand_name(assigns) do
    ~H"""
    <span class="brand-name">
      <span class="brand-name-app">OSNotepad</span>
      <span class="brand-name-by">By osworks.in</span>
    </span>
    """
  end

  @doc "The app's version, as shown to users (from mix.exs)."
  def app_version, do: :notepad |> Application.spec(:vsn) |> to_string()

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div
      id={@id}
      aria-live="polite"
      class="toasts"
    >
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title="Lost contact with the app"
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Reconnecting… <.icon name="hero-arrow-path" class="ml-1 size-3 spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title="Something went wrong"
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Reconnecting… <.icon name="hero-arrow-path" class="ml-1 size-3 spin" />
      </.flash>
    </div>
    """
  end
end
