defmodule NotepadWeb.Layouts do
  @moduledoc """
  Page layouts: `app/1` for signed-in screens (a sidebar with navigation,
  the theme switch, the account and sign-out on every screen, FR-04, then a
  top bar and the page) and `auth/1` for the sign-in and set-up pages.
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
  attr :active, :atom, default: nil, doc: "the navigation item to highlight"
  attr :title, :string, default: "Notepad", doc: "the page title in the top bar"
  attr :count, :any, default: nil, doc: "a count shown after the title"
  attr :note_count, :any, default: nil, doc: "the number shown beside Notes in the sidebar"
  attr :wide, :boolean, default: false, doc: "let the page use the full width"
  attr :bare, :boolean, default: false, doc: "no page padding (the notes panes)"

  slot :actions, doc: "buttons at the right of the top bar"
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
      <div
        class="scrim nav-scrim"
        phx-click={JS.remove_class("nav-open", to: "#app-shell")}
        aria-hidden="true"
      >
      </div>

      <aside id="sidebar" class="sidebar" aria-label="Main">
        <div class="sidebar-head">
          <.link navigate={~p"/"} id="brand" class="flex min-w-0 flex-1 items-center gap-2.5">
            <.app_logo id="brand-logo" class="app-logo size-7" />
            <span class="text-[14px] font-semibold tracking-tight">Notepad</span>
          </.link>
          <.button
            variant="ghost"
            size="sm"
            square
            icon="hero-x-mark"
            class="sidebar-close"
            aria-label="Close menu"
            phx-click={JS.remove_class("nav-open", to: "#app-shell")}
          />
        </div>

        <nav id="main-nav" class="sidebar-nav">
          <p class="nav-section">Workspace</p>
          <.nav_item
            navigate={~p"/"}
            active={@active == :notes}
            icon="hero-document-text"
            id="nav-notes"
            badge={@note_count}
          >
            {if Authz.admin?(@current_user), do: "All notes", else: "My notes"}
          </.nav_item>
          <.nav_item
            navigate={~p"/?filter=starred"}
            active={@active == :starred}
            icon="hero-star"
            id="nav-starred"
          >
            Starred
          </.nav_item>
          <%= if Authz.admin?(@current_user) do %>
            <p class="nav-section">Admin</p>
            <.nav_item
              navigate={~p"/admin/users"}
              active={@active == :users}
              icon="hero-users"
              id="nav-users"
            >
              Users
            </.nav_item>
            <.nav_item
              navigate={~p"/admin/activity"}
              active={@active == :activity}
              icon="hero-clock"
              id="nav-activity"
            >
              Activity
            </.nav_item>
            <.nav_item
              navigate={~p"/admin/backup"}
              active={@active == :backup}
              icon="hero-archive-box"
              id="nav-backup"
            >
              Backup
            </.nav_item>
          <% end %>
        </nav>

        <div class="sidebar-foot">
          <div class="flex items-center justify-between gap-2 px-2 py-1">
            <span class="text-[12px] text-ink-3">Theme</span>
            <.theme_switch />
          </div>
          <.link
            navigate={~p"/account"}
            id="nav-account"
            class="user-chip"
            aria-current={@active == :account && "page"}
            title="Your account"
          >
            <.avatar name={@current_user.username} />
            <span class="min-w-0 flex-1">
              <span class="block truncate font-medium text-ink">{@current_user.username}</span>
              <span class="block text-[11.5px] text-ink-3">
                {if Authz.admin?(@current_user), do: "Admin", else: "User"} · Account
              </span>
            </span>
            <.icon name="hero-chevron-right-mini" class="size-4 text-ink-4" />
          </.link>
          <.link href={~p"/logout"} method="delete" id="sign-out" class="nav-item">
            <.icon name="hero-arrow-right-start-on-rectangle" class="nav-icon" /> Sign out
          </.link>
          <p class="sidebar-legal">
            <.link href={~p"/terms"} id="nav-terms">Terms</.link>
            <span aria-hidden="true">·</span>
            <.link href={~p"/privacy"} id="nav-privacy">Privacy</.link>
            <span aria-hidden="true">·</span>
            <span>v{app_version()}</span>
          </p>
        </div>
      </aside>

      <div class="main-col">
        <div class="main-card">
          <header class="topbar">
            <.button
              variant="ghost"
              size="sm"
              square
              icon="hero-bars-3"
              class="topbar-menu"
              aria-label="Open menu"
              phx-click={JS.add_class("nav-open", to: "#app-shell")}
            />
            <.icon :if={page_icon(@active)} name={page_icon(@active)} class="topbar-icon" />
            <h1 id="page-title" class="topbar-title">{@title}</h1>
            <span :if={@count} class="topbar-count">{@count}</span>
            <div :if={@actions != []} class="topbar-actions">{render_slot(@actions)}</div>
          </header>

          <main id="main" class="panel">
            <%= if @bare do %>
              {render_slot(@inner_block)}
            <% else %>
              <div class={["page", @wide && "max-w-none"]}>
                {render_slot(@inner_block)}
              </div>
            <% end %>
          </main>
        </div>
      </div>
    </div>

    <.flash_group flash={@flash} />
    """
  end

  defp page_icon(:notes), do: "hero-document-text"
  defp page_icon(:starred), do: "hero-star"
  defp page_icon(:users), do: "hero-users"
  defp page_icon(:activity), do: "hero-clock"
  defp page_icon(:backup), do: "hero-archive-box"
  defp page_icon(:account), do: "hero-user-circle"
  defp page_icon(_), do: nil

  attr :navigate, :string, required: true
  attr :active, :boolean, default: false
  attr :icon, :string, required: true
  attr :id, :string, required: true
  attr :badge, :any, default: nil
  slot :inner_block, required: true

  defp nav_item(assigns) do
    ~H"""
    <.link navigate={@navigate} id={@id} aria-current={@active && "page"} class="nav-item">
      <.icon name={@icon} class="nav-icon" />
      <span class="truncate">{render_slot(@inner_block)}</span>
      <span :if={@badge} class="nav-badge">{format_count(@badge)}</span>
    </.link>
    """
  end

  defp format_count(n) when is_integer(n) and n >= 10_000, do: "#{div(n, 1000)}k"
  defp format_count(n), do: to_string(n)

  @doc """
  The light / dark / system switch. The active choice is drawn from
  `<html data-theme>` in CSS, and app.js stores the choice in a cookie.
  """
  def theme_switch(assigns) do
    ~H"""
    <div id="theme-switch" class="seg" role="group" aria-label="Colour theme">
      <button
        :for={
          {choice, icon, label} <- [
            {"light", "hero-sun-mini", "Light"},
            {"dark", "hero-moon-mini", "Dark"},
            {"system", "hero-computer-desktop-mini", "Same as the desktop"}
          ]
        }
        type="button"
        id={"theme-#{choice}"}
        class="seg-btn"
        data-choice={choice}
        title={label}
        aria-label={label}
        phx-click={JS.dispatch("notepad:set-theme", detail: %{theme: choice})}
      >
        <.icon name={icon} />
      </button>
    </div>
    """
  end

  @doc """
  Notepad's logo: the same blue document tile as the desktop icon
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
      aria-label="Notepad"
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
  left-aligned column in the middle, and the version with the Terms and
  Privacy links at the bottom.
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
          <.app_logo id="auth-logo" class="app-logo size-8" />
          <span class="auth-brand-name">Notepad</span>
          <span class="auth-brand-by">by OS Works</span>
        </span>
        <div class="ml-auto"><.theme_switch /></div>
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
        <span class="inline-flex items-center gap-1.5">
          <.icon name="hero-lock-closed-mini" class="size-3.5" /> Works offline on this computer
        </span>
        <span aria-hidden="true">·</span>
        <span id="app-version">v{app_version()}</span>
        <span aria-hidden="true">·</span>
        <.link href={~p"/terms"} class="auth-foot-link">Terms</.link>
        <.link href={~p"/privacy"} class="auth-foot-link">Privacy</.link>
      </footer>
    </div>
    <.flash_group flash={@flash} />
    """
  end

  @doc """
  The reading layout of the Terms of Service and Privacy Policy pages, open
  to everyone, signed in or not.
  """
  attr :flash, :map, required: true
  attr :title, :string, required: true
  attr :updated, :string, required: true
  attr :back, :string, required: true, doc: "where the back link goes"
  attr :back_label, :string, required: true
  slot :inner_block, required: true

  def doc(assigns) do
    ~H"""
    <div class="doc-shell">
      <header class="doc-top">
        <.link href={@back} id="doc-back" class="btn btn-ghost btn-sm">
          <.icon name="hero-arrow-left" /> {@back_label}
        </.link>
        <span class="auth-brand ml-auto">
          <.app_logo id="doc-logo" class="app-logo size-6" />
          <span class="auth-brand-name">Notepad</span>
        </span>
      </header>
      <main class="doc-main">
        <article id="doc" class="doc-prose">
          <p class="doc-kicker">Notepad · OS Works</p>
          <h1>{@title}</h1>
          <p class="doc-updated">Last updated {@updated}</p>
          {render_slot(@inner_block)}
        </article>
        <nav class="doc-nav" aria-label="Documents">
          <.link
            href={~p"/terms"}
            id="doc-terms"
            aria-current={@title == "Terms of Service" && "page"}
          >
            Terms of Service
          </.link>
          <.link
            href={~p"/privacy"}
            id="doc-privacy"
            aria-current={@title == "Privacy Policy" && "page"}
          >
            Privacy Policy
          </.link>
        </nav>
      </main>
    </div>
    <.flash_group flash={@flash} />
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
