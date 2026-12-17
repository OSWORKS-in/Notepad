defmodule NotepadWeb.Layouts do
  @moduledoc """
  Page layouts: `app/1` for signed-in screens (a sidebar with navigation,
  the account and sign-out on every screen, FR-04, with a confirmation before
  signing out, then a top bar and the page) and `auth/1` for the sign-in and set-up pages.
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
          <button
            type="button"
            id="sign-out"
            class="nav-item w-full cursor-pointer"
            aria-haspopup="dialog"
            phx-click={show_sign_out()}
          >
            <.icon name="hero-arrow-right-start-on-rectangle" class="nav-icon" /> Sign out
          </button>
          <p class="sidebar-legal">
            <.link href={~p"/terms"} id="nav-terms">Terms</.link>
            <span aria-hidden="true">·</span>
            <.link href={~p"/privacy"} id="nav-privacy">Privacy</.link>
            <span aria-hidden="true">·</span>
            <span>v{app_version()}</span>
          </p>
        </div>
      </aside>

      <%!-- Shown and hidden in the browser only, so every screen gets it without its own events.
           Fixed, so the wrapper never takes a cell of the shell grid. --%>
      <div id="sign-out-modal" class="fixed inset-0 z-[70] hidden">
        <.dialog
          id="sign-out-dialog"
          title="Sign out of Notepad?"
          tone="warn"
          icon="hero-arrow-right-start-on-rectangle"
          on_close={JS.hide(to: "#sign-out-modal")}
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
          <.app_logo id="auth-logo" class="app-logo size-8" />
          <span class="auth-brand-name">Notepad</span>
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

  The page is built from slots: a few `point`s for the "At a glance" strip,
  the lead text as the inner block, and one `section` per numbered part. The
  sections also make the "On this page" list, so a link and its section can
  never get out of step.
  """
  attr :flash, :map, required: true
  attr :title, :string, required: true
  attr :updated, :string, required: true
  attr :back, :string, required: true, doc: "where the back link goes"
  attr :back_label, :string, required: true

  slot :inner_block, required: true, doc: "the lead text, shown before the sections"

  slot :point, doc: "one key point in the At a glance strip" do
    attr :icon, :string, required: true
    attr :title, :string, required: true
  end

  slot :section, required: true, doc: "one numbered part of the document" do
    attr :id, :string, required: true
    attr :title, :string, required: true
    attr :icon, :string, required: true
  end

  def doc(assigns) do
    assigns = assign(assigns, :numbered, Enum.with_index(assigns.section, 1))

    ~H"""
    <div class="doc-shell">
      <header class="doc-top">
        <.link href={@back} id="doc-back" class="btn btn-ghost btn-sm">
          <.icon name="hero-arrow-left" /> {@back_label}
        </.link>
        <span class="auth-brand mx-auto">
          <.app_logo id="doc-logo" class="app-logo size-6" />
          <span class="auth-brand-name">Notepad</span>
        </span>
        <button
          type="button"
          id="doc-print"
          class="btn btn-ghost btn-sm"
          data-print
          title="Print or save as PDF"
        >
          <.icon name="hero-printer" /> Print
        </button>
      </header>

      <main class="doc-main">
        <aside class="doc-aside" aria-label="On this page">
          <nav id="doc-toc" class="doc-toc" data-doc-toc>
            <p class="doc-toc-title">On this page</p>
            <.doc_toc_links numbered={@numbered} />
          </nav>
        </aside>

        <article id="doc" class="doc-article">
          <header class="doc-head">
            <nav class="doc-tabs" aria-label="Documents">
              <.link
                href={~p"/terms"}
                id="doc-terms"
                aria-current={@title == "Terms of Service" && "page"}
              >
                <.icon name="hero-document-text" class="size-4" /> Terms of Service
              </.link>
              <.link
                href={~p"/privacy"}
                id="doc-privacy"
                aria-current={@title == "Privacy Policy" && "page"}
              >
                <.icon name="hero-shield-check" class="size-4" /> Privacy Policy
              </.link>
            </nav>
            <p class="doc-kicker">Notepad · OS Works</p>
            <h1>{@title}</h1>
            <p class="doc-updated">
              <.icon name="hero-calendar" class="size-4" /> Last updated {@updated}
            </p>
            <div class="doc-prose doc-intro">{render_slot(@inner_block)}</div>
          </header>

          <section
            :if={@point != []}
            id="doc-summary"
            class="doc-summary"
            aria-labelledby="doc-summary-title"
          >
            <h2 id="doc-summary-title" class="doc-summary-title">At a glance</h2>
            <ul class="doc-points">
              <li :for={point <- @point} class="doc-point">
                <span class="doc-point-icon"><.icon name={point.icon} class="size-5" /></span>
                <span>
                  <strong>{point.title}</strong>
                  <span class="doc-point-text">{render_slot(point)}</span>
                </span>
              </li>
            </ul>
          </section>

          <details class="doc-toc-mobile" id="doc-toc-mobile">
            <summary>
              <.icon name="hero-list-bullet" class="size-4" /> On this page
              <.icon name="hero-chevron-down" class="doc-toc-chevron size-4 ml-auto" />
            </summary>
            <.doc_toc_links numbered={@numbered} />
          </details>

          <section
            :for={{section, n} <- @numbered}
            id={section.id}
            class="doc-section"
            aria-labelledby={"#{section.id}-title"}
          >
            <div class="doc-section-head">
              <span class="doc-section-icon"><.icon name={section.icon} class="size-5" /></span>
              <h2 id={"#{section.id}-title"}>
                <span class="doc-section-num">{n}</span>
                {section.title}
              </h2>
            </div>
            <div class="doc-prose">{render_slot(section)}</div>
          </section>

          <footer class="doc-foot">
            <p>
              Questions about this page go to your Admin. Notepad is made by OS Works.
            </p>
            <a href="#doc" class="doc-top-link">
              <.icon name="hero-arrow-up" class="size-4" /> Back to top
            </a>
          </footer>
        </article>
      </main>
    </div>
    <.flash_group flash={@flash} />
    """
  end

  attr :numbered, :list, required: true

  defp doc_toc_links(assigns) do
    ~H"""
    <ol class="doc-toc-list">
      <li :for={{section, n} <- @numbered}>
        <a href={"##{section.id}"} data-toc-link={section.id}>
          <span class="doc-toc-num">{n}</span> {section.title}
        </a>
      </li>
    </ol>
    """
  end

  defp show_sign_out do
    JS.show(to: "#sign-out-modal")
    |> JS.focus_first(to: "#sign-out-dialog-actions")
  end

  # Esc and the backdrop only hide it (Esc fires on every screen, so it must not
  # move focus); Cancel also puts focus back on the Sign out button.
  defp hide_sign_out do
    JS.hide(to: "#sign-out-modal")
    |> JS.focus(to: "#sign-out")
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
