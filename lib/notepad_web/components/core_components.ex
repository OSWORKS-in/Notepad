defmodule NotepadWeb.CoreComponents do
  @moduledoc """
  The building blocks of every screen: buttons, form inputs, toasts, tables,
  tags, side sheets and dialogs.

  They draw with the OSWORKS Model 2 kit: the classes are defined in plain CSS
  in `assets/css/osworks-ui.css`, and the colours come from the tokens in
  `assets/css/theme.css`, which serve both the light and the dark theme.
  """
  use Phoenix.Component

  alias Phoenix.LiveView.JS

  @doc """
  Renders a flash notice as a toast (the flash group puts them bottom right).

  ## Examples

      <.flash kind={:info} flash={@flash} />
  """
  attr :id, :string, doc: "the optional id of flash container"
  attr :flash, :map, default: %{}, doc: "the map of flash messages to display"
  attr :title, :string, default: nil
  attr :kind, :atom, values: [:info, :error], doc: "used for styling and flash lookup"
  attr :rest, :global, doc: "the arbitrary HTML attributes to add to the flash container"

  slot :inner_block, doc: "the optional inner block that renders the flash message"

  def flash(assigns) do
    assigns = assign_new(assigns, :id, fn -> "flash-#{assigns.kind}" end)

    ~H"""
    <div
      :if={msg = render_slot(@inner_block) || Phoenix.Flash.get(@flash, @kind)}
      id={@id}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> hide("##{@id}")}
      role={if(@kind == :error, do: "alert", else: "status")}
      class={["toast", "toast-#{@kind}"]}
      phx-hook=".AutoDismiss"
      data-auto-dismiss={@kind == :info}
      {@rest}
    >
      <.icon :if={@kind == :info} name="hero-check-circle-solid" class="toast-icon" />
      <.icon :if={@kind == :error} name="hero-exclamation-circle-solid" class="toast-icon" />
      <div class="min-w-0 flex-1">
        <p :if={@title} class="toast-title">{@title}</p>
        <p class="toast-text" data-msg>{msg}</p>
      </div>
      <button type="button" class="toast-close" aria-label="close">
        <.icon name="hero-x-mark-mini" class="size-4" />
      </button>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".AutoDismiss">
      // Success notices close themselves after a few seconds, so they do not
      // sit over the editor footer. The timer waits while the pointer is on the
      // toast or it has focus, and restarts when a new message replaces it.
      // Error notices (no data-auto-dismiss) stay until closed. The hook name is
      // written literally above: LiveView qualifies a colocated hook's ".Name"
      // only in a literal phx-hook, never in a computed one. A longer message
      // (say, one naming a backup file) stays longer: 4 s, plus time to read.
      const delay = (text) => Math.min(15000, Math.max(4000, text.length * 70))
      export default {
        mounted() {
          this.msg = this.text()
          this.hold = false
          this.el.addEventListener("mouseenter", () => { this.hold = true; this.stop() })
          this.el.addEventListener("mouseleave", () => { this.hold = false; this.start() })
          this.el.addEventListener("focusin", () => { this.hold = true; this.stop() })
          this.el.addEventListener("focusout", () => { this.hold = false; this.start() })
          this.start()
        },
        updated() {
          if (this.text() !== this.msg) { this.msg = this.text(); this.start() }
        },
        destroyed() { this.stop() },
        text() { return this.el.querySelector("[data-msg]")?.textContent || "" },
        stop() { clearTimeout(this.timer) },
        start() {
          this.stop()
          if (this.hold || !this.el.hasAttribute("data-auto-dismiss")) return
          this.timer = setTimeout(() => {
            this.liveSocket.execJS(this.el, this.el.getAttribute("phx-click"))
          }, delay(this.msg))
        }
      }
    </script>
    """
  end

  @doc """
  Renders a button, or a link styled as a button when `href`, `navigate` or
  `patch` is given.

  `icon` draws a leading icon; with `square` the button is icon-only (give it
  an `aria-label`).

  ## Examples

      <.button>Save</.button>
      <.button variant="primary" icon="hero-plus">Save</.button>
      <.button navigate={~p"/"}>Home</.button>
      <.button variant="ghost" square icon="hero-x-mark" aria-label="Close" />
  """
  attr :rest, :global,
    include: ~w(href navigate patch replace method download name value disabled form type)

  attr :class, :any, default: nil

  attr :variant, :string,
    default: "secondary",
    values: ~w(primary secondary danger danger-ghost ghost success dark)

  attr :size, :string, default: "md", values: ~w(xs sm md)
  attr :icon, :string, default: nil, doc: "a hero-* icon drawn before the label"
  attr :square, :boolean, default: false, doc: "an icon-only square button"
  slot :inner_block

  def button(%{rest: rest} = assigns) do
    assigns =
      assign(assigns, :classes, [
        "btn",
        variant_class(assigns.variant),
        assigns.size == "sm" && "btn-sm",
        assigns.size == "xs" && "btn-xs",
        assigns.square && "btn-icon",
        assigns.class
      ])

    link? = rest[:href] || rest[:navigate] || rest[:patch]

    cond do
      link? && rest[:disabled] ->
        # <a disabled> still navigates, so a disabled link is drawn as plain text.
        assigns = assign(assigns, :dom_id, rest[:id])

        ~H"""
        <span id={@dom_id} class={@classes} aria-disabled="true">
          <.icon :if={@icon} name={@icon} />
          {render_slot(@inner_block)}
        </span>
        """

      link? ->
        ~H"""
        <.link class={@classes} {@rest}>
          <.icon :if={@icon} name={@icon} />
          {render_slot(@inner_block)}
        </.link>
        """

      true ->
        assigns = assign_new(assigns, :type, fn -> rest[:type] || "button" end)

        ~H"""
        <button type={@type} class={@classes} {@rest}>
          <.icon :if={@icon} name={@icon} />
          {render_slot(@inner_block)}
        </button>
        """
    end
  end

  defp variant_class("primary"), do: "btn-primary"
  defp variant_class("danger"), do: "btn-danger"
  defp variant_class("danger-ghost"), do: "btn-danger-ghost"
  defp variant_class("ghost"), do: "btn-ghost"
  defp variant_class("success"), do: "btn-success"
  defp variant_class("dark"), do: "btn-dark"
  defp variant_class(_), do: nil

  @doc """
  Renders an input with a label and error messages.

  A `Phoenix.HTML.FormField` may be passed as `field`, which fills in the
  name, id and value. Otherwise those are given directly.

  `icon` puts a small icon at the start of the box. A password box always gets
  an eye button at its end that shows or hides what was typed (app.js handles
  the click, so it works on pages without LiveView too).

  ## Examples

      <.input field={@form[:title]} label="Title" />
      <.input name="q" value={@q} type="search" placeholder="Search" />
  """
  attr :id, :any, default: nil
  attr :name, :any
  attr :label, :string, default: nil
  attr :hint, :string, default: nil
  attr :value, :any

  attr :type, :string,
    default: "text",
    values: ~w(checkbox date email number password search select tel text textarea hidden)

  attr :field, Phoenix.HTML.FormField,
    doc: "a form field struct retrieved from the form, for example: @form[:email]"

  attr :errors, :list, default: []
  attr :checked, :boolean, doc: "the checked flag for checkbox inputs"
  attr :prompt, :string, default: nil, doc: "the prompt for select inputs"
  attr :options, :list, doc: "the options to pass to Phoenix.HTML.Form.options_for_select/2"
  attr :multiple, :boolean, default: false, doc: "the multiple flag for select inputs"
  attr :class, :any, default: nil, doc: "the input class to use over defaults"
  attr :wrapper_class, :any, default: nil
  attr :icon, :string, default: nil, doc: "a hero icon shown at the start of the box"

  attr :rest, :global,
    include:
      ~w(accept autocomplete autofocus cols disabled form inputmode list max maxlength min
                minlength multiple pattern placeholder readonly required rows size step spellcheck)

  def input(%{field: %Phoenix.HTML.FormField{} = field} = assigns) do
    errors = if Phoenix.Component.used_input?(field), do: field.errors, else: []

    assigns
    |> assign(field: nil, id: assigns.id || field.id)
    |> assign(:errors, Enum.map(errors, &translate_error(&1)))
    |> assign_new(:name, fn -> if assigns.multiple, do: field.name <> "[]", else: field.name end)
    |> assign_new(:value, fn -> field.value end)
    |> input()
  end

  def input(%{type: "hidden"} = assigns) do
    ~H"""
    <input type="hidden" id={@id} name={@name} value={@value} {@rest} />
    """
  end

  def input(%{type: "checkbox"} = assigns) do
    assigns =
      assign_new(assigns, :checked, fn ->
        Phoenix.HTML.Form.normalize_value("checkbox", assigns[:value])
      end)

    ~H"""
    <div class={["field", @wrapper_class]}>
      <label for={@id} class="check">
        <input
          type="hidden"
          name={@name}
          value="false"
          disabled={@rest[:disabled]}
          form={@rest[:form]}
        />
        <input
          type="checkbox"
          id={@id}
          name={@name}
          value="true"
          checked={@checked}
          class={@class}
          {@rest}
        />
        {@label}
      </label>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "select"} = assigns) do
    ~H"""
    <div class={["field", @wrapper_class]}>
      <.label :if={@label} for={@id}>{@label}</.label>
      <select
        id={@id}
        name={@name}
        class={@class || ["select", @errors != [] && "input-error"]}
        multiple={@multiple}
        aria-invalid={@errors != [] && "true"}
        {@rest}
      >
        <option :if={@prompt} value="">{@prompt}</option>
        {Phoenix.HTML.Form.options_for_select(@options, @value)}
      </select>
      <p :if={@hint && @errors == []} class="field-hint">{@hint}</p>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "textarea"} = assigns) do
    ~H"""
    <div class={["field", @wrapper_class]}>
      <.label :if={@label} for={@id}>{@label}</.label>
      <textarea
        id={@id}
        name={@name}
        class={@class || ["textarea", @errors != [] && "input-error"]}
        aria-invalid={@errors != [] && "true"}
        {@rest}
      >{Phoenix.HTML.Form.normalize_value("textarea", @value)}</textarea>
      <p :if={@hint && @errors == []} class="field-hint">{@hint}</p>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{type: "password"} = assigns) do
    ~H"""
    <div class={["field", @wrapper_class]}>
      <.label :if={@label} for={@id}>{@label}</.label>
      <div class={["input-wrap input-wrap-reveal", @icon && "input-wrap-icon"]}>
        <.icon :if={@icon} name={@icon} class="input-lead" />
        <input
          type="password"
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value("password", @value)}
          class={@class || ["input", @errors != [] && "input-error"]}
          aria-invalid={@errors != [] && "true"}
          {@rest}
        />
        <button
          type="button"
          class="reveal-btn"
          data-reveal={@id}
          aria-controls={@id}
          aria-pressed="false"
          aria-label="Show password"
          title="Show password"
        >
          <.icon name="hero-eye" class="reveal-show" />
          <.icon name="hero-eye-slash" class="reveal-hide" />
        </button>
      </div>
      <p :if={@hint && @errors == []} class="field-hint">{@hint}</p>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(%{icon: icon} = assigns) when is_binary(icon) do
    ~H"""
    <div class={["field", @wrapper_class]}>
      <.label :if={@label} for={@id}>{@label}</.label>
      <div class="input-wrap input-wrap-icon">
        <.icon name={@icon} class="input-lead" />
        <input
          type={@type}
          name={@name}
          id={@id}
          value={Phoenix.HTML.Form.normalize_value(@type, @value)}
          class={@class || ["input", @errors != [] && "input-error"]}
          aria-invalid={@errors != [] && "true"}
          {@rest}
        />
      </div>
      <p :if={@hint && @errors == []} class="field-hint">{@hint}</p>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  def input(assigns) do
    ~H"""
    <div class={["field", @wrapper_class]}>
      <.label :if={@label} for={@id}>{@label}</.label>
      <input
        type={@type}
        name={@name}
        id={@id}
        value={Phoenix.HTML.Form.normalize_value(@type, @value)}
        class={
          @class ||
            [
              "input",
              @type == "date" && @value in [nil, ""] && "input-empty",
              @errors != [] && "input-error"
            ]
        }
        aria-invalid={@errors != [] && "true"}
        {@rest}
      />
      <p :if={@hint && @errors == []} class="field-hint">{@hint}</p>
      <.error :for={msg <- @errors}>{msg}</.error>
    </div>
    """
  end

  attr :for, :string, default: nil
  slot :inner_block, required: true

  defp label(assigns) do
    ~H"""
    <label for={@for} class="field-label">
      {render_slot(@inner_block)}
    </label>
    """
  end

  slot :inner_block, required: true

  @doc false
  def error(assigns) do
    ~H"""
    <p class="field-error">
      <.icon name="hero-exclamation-circle-mini" class="size-4 shrink-0" />
      {render_slot(@inner_block)}
    </p>
    """
  end

  @doc """
  A section heading inside a page (the page title itself is in the top bar),
  with an optional subtitle and actions.
  """
  attr :class, :any, default: nil
  slot :inner_block, required: true
  slot :subtitle
  slot :actions

  def header(assigns) do
    ~H"""
    <header class={["mb-3 flex flex-wrap items-end justify-between gap-3", @class]}>
      <div class="min-w-0">
        <h2 class="text-base font-semibold tracking-tight text-ink">
          {render_slot(@inner_block)}
        </h2>
        <p :if={@subtitle != []} class="mt-0.5 text-ink-3">
          {render_slot(@subtitle)}
        </p>
      </div>
      <div :if={@actions != []} class="flex flex-wrap items-center gap-2">
        {render_slot(@actions)}
      </div>
    </header>
    """
  end

  @doc "A bordered card, for grouping content."
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def panel(assigns) do
    ~H"""
    <section class={["card", @class]} {@rest}>
      {render_slot(@inner_block)}
    </section>
    """
  end

  @doc """
  A card with an icon, a title and a description in its head.

  ## Examples

      <.card id="backup-panel" icon="hero-arrow-down-tray" title="Make a backup">
        <:desc>Copies the database to a folder or USB drive.</:desc>
        ...
      </.card>
  """
  attr :id, :string, default: nil
  attr :class, :any, default: nil
  attr :icon, :string, default: nil
  attr :tone, :string, default: "brand", values: ~w(brand warn)
  attr :title, :string, required: true
  attr :rest, :global
  slot :desc
  slot :actions
  slot :inner_block, required: true

  def card(assigns) do
    ~H"""
    <section id={@id} class={["card", @class]} {@rest}>
      <header class="card-head">
        <div :if={@icon} class={["card-icon", @tone == "warn" && "card-icon-warn"]}>
          <.icon name={@icon} />
        </div>
        <div class="min-w-0 flex-1">
          <h2 class="card-title">{@title}</h2>
          <p :if={@desc != []} class="card-desc">{render_slot(@desc)}</p>
        </div>
        <div :if={@actions != []} class="flex items-center gap-2">{render_slot(@actions)}</div>
      </header>
      <div class="card-body">
        {render_slot(@inner_block)}
      </div>
    </section>
    """
  end

  @doc """
  A summary tile: an icon, a label, a value and an optional line beneath.

  ## Examples

      <.stat_tile id="stat-admins" icon="hero-shield-check" label="Admins">
        2
        <:sub>can see every note</:sub>
      </.stat_tile>
  """
  attr :id, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true
  attr :tone, :string, default: "brand", values: ~w(brand warn)
  attr :class, :any, default: nil
  slot :inner_block, required: true
  slot :sub

  def stat_tile(assigns) do
    ~H"""
    <div id={@id} class={["stat-tile", @tone == "warn" && "stat-tile-warn", @class]}>
      <div class={["card-icon", @tone == "warn" && "card-icon-warn"]}>
        <.icon name={@icon} />
      </div>
      <div class="min-w-0 flex-1">
        <p class="stat-label">{@label}</p>
        <p class="stat-value mt-0.5 truncate">{render_slot(@inner_block)}</p>
        <p :if={@sub != []} class="stat-sub">{render_slot(@sub)}</p>
      </div>
    </div>
    """
  end

  @doc """
  A pastel tag, as in Model 2: gray, yellow, blue, green or red.

  ## Examples

      <.tag color="green" dot>Active</.tag>
  """
  attr :color, :string, default: "gray", values: ~w(gray yellow blue green red)
  attr :dot, :boolean, default: false
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def tag(assigns) do
    ~H"""
    <span class={["tag", @color != "gray" && "tag-#{@color}", @class]} {@rest}>
      <span :if={@dot} class="tag-dot" aria-hidden="true"></span>
      {render_slot(@inner_block)}
    </span>
    """
  end

  @doc """
  A round avatar: the user's photo when they have one, otherwise a white
  person on a circle of the user's own colour. The colour is fixed per
  username, so a person always gets the same one, even after a rename. Pass
  `user` where the user is at hand; places that only know a username (the
  Activity log, history) pass `name`.
  """
  attr :name, :string, default: nil
  attr :user, :map, default: nil, doc: "a `Notepad.Accounts.User`, for the photo and the name"
  attr :size, :string, default: "md", values: ~w(sm md lg)
  attr :class, :any, default: nil
  attr :id, :string, default: nil

  attr :eager, :boolean,
    default: false,
    doc: """
    load and draw the photo at once. With an `id` it also stays on screen
    during a page change, and loads again if it comes up broken. For the
    avatars that every page shows in the same place (the top bar, Account).
    """

  def avatar(assigns) do
    user = assigns.user
    key = assigns.name || (user && user.username) || "?"

    assigns =
      assigns
      |> assign(:name, assigns.name || (user && display_name(user)) || "?")
      |> assign(:colour, :erlang.phash2(key, 10))
      |> assign(:photo, photo_path(user))

    ~H"""
    <img
      :if={@photo && @eager && @id}
      id={@id}
      src={@photo}
      alt=""
      class={[
        "avatar avatar-photo",
        @size == "sm" && "avatar-sm",
        @size == "lg" && "avatar-lg",
        @class
      ]}
      loading="eager"
      decoding="sync"
      phx-hook=".SteadyPhoto"
    />
    <img
      :if={@photo && !(@eager && @id)}
      id={@id}
      src={@photo}
      alt=""
      class={[
        "avatar avatar-photo",
        @size == "sm" && "avatar-sm",
        @size == "lg" && "avatar-lg",
        @class
      ]}
      loading={if(@eager, do: "eager", else: "lazy")}
      decoding={if(@eager, do: "sync", else: "async")}
    />
    <%!-- A page change puts a new <img> on the page. The desktop window keeps
         no pictures in memory, so it loads that photo again, and the photo
         was missing for a moment on every page change. Copies that are
         already loaded are kept here: one stands in until the new <img> is
         ready.

         That new <img> can also come up broken until the page is reloaded.
         Then this one photo is loaded again, up to three times in a row. --%>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".SteadyPhoto">
      // Loaded copies of the user's photo: one for each place that can show
      // it at the same time (the top bar and Account).
      const PLACES = 2
      let copies = []
      let copiesOf = null

      const addressOf = img => img.getAttribute("src").replace(/&retry=\d+$/, "")
      const loaded = img => img.complete && img.naturalWidth > 0

      const keepCopies = address => {
        if (copiesOf === address) return
        copiesOf = address
        copies = Array.from({length: PLACES}, () => {
          const img = new Image()
          img.alt = ""
          img.decoding = "sync"
          img.src = address
          return {img, used: false}
        })
      }

      export default {
        mounted() {
          this.tries = 0
          this.onError = () => this.retry()
          this.onLoad = () => this.ready()
          this.el.addEventListener("error", this.onError)
          this.el.addEventListener("load", this.onLoad)
          if (loaded(this.el)) this.ready()
          else this.standIn()
          this.check()
        },
        updated() { this.check() },
        destroyed() {
          clearTimeout(this.timer)
          this.el.removeEventListener("error", this.onError)
          this.el.removeEventListener("load", this.onLoad)
          if (this.copy) this.copy.used = false
        },
        standIn() {
          if (copiesOf !== addressOf(this.el)) return
          this.copy = copies.find(copy => !copy.used && loaded(copy.img))
          if (!this.copy) return
          this.copy.used = true
          this.copy.img.className = this.el.className
          this.el.before(this.copy.img)
          this.el.style.display = "none"
        },
        ready() {
          this.tries = 0
          if (this.copy) {
            this.el.style.display = ""
            this.copy.img.remove()
            this.copy.used = false
            this.copy = null
          }
          keepCopies(addressOf(this.el))
        },
        check() {
          if (this.el.complete && this.el.naturalWidth === 0) this.retry()
        },
        retry() {
          if (this.tries >= 3) return
          this.tries += 1
          clearTimeout(this.timer)
          this.timer = setTimeout(() => {
            const url = new URL(this.el.getAttribute("src"), window.location.href)
            url.searchParams.set("retry", String(this.tries))
            this.el.src = url.pathname + url.search
          }, 200 * this.tries)
        }
      }
    </script>
    <span
      :if={!@photo}
      id={@id}
      class={[
        "avatar",
        "avatar-c#{@colour}",
        @size == "sm" && "avatar-sm",
        @size == "lg" && "avatar-lg",
        @class
      ]}
      title={@name}
      aria-hidden="true"
    >
      <.icon name="hero-user-solid" class="avatar-person size-[86%] translate-y-[16%]" />
    </span>
    """
  end

  @doc "The name a user chose to be shown by (`Notepad.Accounts.display_name/1`)."
  defdelegate display_name(user), to: Notepad.Accounts

  @doc "The URL of a user's photo, or nil when they have none."
  # A plain string: verified routes here would make every component depend on
  # the router. `NotepadWeb.UserPhotoController` serves it.
  def photo_path(%{id: id, photo_updated_at: %DateTime{} = at}) when is_integer(id),
    do: "/users/#{id}/photo?v=#{DateTime.to_unix(at, :millisecond)}"

  def photo_path(_), do: nil

  @doc """
  A small file icon for an export or import format: a page with a coloured
  band naming the format (PDF red, DOC blue, XLS green, CSV teal).
  """
  attr :format, :atom, required: true, values: [:pdf, :docx, :xlsx, :csv]
  attr :class, :any, default: nil

  def file_icon(assigns) do
    {label, colour} =
      case assigns.format do
        :pdf -> {"PDF", "#dc2626"}
        :docx -> {"DOC", "#2563eb"}
        :xlsx -> {"XLS", "#15803d"}
        :csv -> {"CSV", "#0f766e"}
      end

    assigns = assign(assigns, label: label, colour: colour)

    ~H"""
    <svg class={["file-icon", @class]} viewBox="0 0 24 28" aria-hidden="true" focusable="false">
      <path
        d="M5 1.5h10.5L21 7v18.5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1v-23a1 1 0 0 1 1-1z"
        class="file-icon-page"
      />
      <path d="M15.5 1.5V6a1 1 0 0 0 1 1H21" class="file-icon-fold" />
      <rect x="1" y="14" width="18" height="9" rx="2" fill={@colour} />
      <text x="10" y="20.7" text-anchor="middle" class="file-icon-label">{@label}</text>
    </svg>
    """
  end

  @doc """
  The desktop system something was done on: Windows, Linux or macOS. A dash
  when it is not known (entries from before version 0.7.0).
  """
  attr :os, :string, default: nil
  attr :class, :any, default: nil

  def desktop_os(assigns) do
    assigns = assign(assigns, :name, os_name(assigns.os))

    ~H"""
    <span :if={@name} class={["desktop-os", @class]} data-os={@os}>
      <.icon name="hero-computer-desktop-micro" class="size-3.5" />
      {@name}
    </span>
    <span :if={!@name} class={["desktop-os", @class]} title="The system was not recorded">–</span>
    """
  end

  defp os_name("windows"), do: "Windows"
  defp os_name("linux"), do: "Linux"
  defp os_name("macos"), do: "macOS"
  defp os_name(_), do: nil

  @doc "A keyboard key, as in Ctrl K."
  slot :inner_block, required: true
  attr :class, :any, default: nil

  def kbd(assigns) do
    ~H"""
    <kbd class={["kbd", @class]}>{render_slot(@inner_block)}</kbd>
    """
  end

  @doc """
  An empty state: an icon, a title, a line of text and optional actions.
  """
  attr :id, :string, default: nil
  attr :icon, :string, default: "hero-document-text"
  attr :title, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block
  slot :actions

  def empty_state(assigns) do
    ~H"""
    <div id={@id} class={["empty-state", @class]}>
      <div class="empty-icon"><.icon name={@icon} /></div>
      <p class="empty-title">{@title}</p>
      <p :if={@inner_block != []} class="empty-text">{render_slot(@inner_block)}</p>
      <div :if={@actions != []} class="empty-actions">{render_slot(@actions)}</div>
    </div>
    """
  end

  @doc """
  First / previous / next / last page buttons, as patch links.

  `path` is a function from a page number to its path. The buttons keep the
  ids `first-page`, `prev-page`, `next-page` and `last-page`.
  """
  attr :id, :string, default: "pager"
  attr :page, :integer, required: true
  attr :total_pages, :integer, required: true
  attr :path, :any, required: true
  attr :class, :any, default: nil
  slot :inner_block, doc: "a summary on the left, such as 'Showing 1–50 of 812'"

  def pager(assigns) do
    ~H"""
    <nav id={@id} class={["pager", @class]} aria-label="Pages">
      <div class="min-w-0">{render_slot(@inner_block)}</div>
      <div class="pager-buttons">
        <.button
          id="first-page"
          size="sm"
          variant="ghost"
          square
          icon="hero-chevron-double-left-mini"
          aria-label="First page"
          title="First page"
          patch={@path.(1)}
          disabled={@page <= 1}
        />
        <.button
          id="prev-page"
          size="sm"
          variant="ghost"
          square
          icon="hero-chevron-left-mini"
          aria-label="Previous page"
          title="Previous page"
          patch={@path.(@page - 1)}
          disabled={@page <= 1}
        />
        <span class="pager-pos">{@page} / {max(@total_pages, 1)}</span>
        <.button
          id="next-page"
          size="sm"
          variant="ghost"
          square
          icon="hero-chevron-right-mini"
          aria-label="Next page"
          title="Next page"
          patch={@path.(@page + 1)}
          disabled={@page >= @total_pages}
        />
        <.button
          id="last-page"
          size="sm"
          variant="ghost"
          square
          icon="hero-chevron-double-right-mini"
          aria-label="Last page"
          title="Last page"
          patch={@path.(@total_pages)}
          disabled={@page >= @total_pages}
        />
      </div>
    </nav>
    """
  end

  @doc """
  A side sheet (Model 2's side panel): 480px, or 920px when `wide`; a bottom
  sheet on narrow windows. Render it with `:if`; `on_close` (an event name or
  a `JS` command) runs on Esc, on the backdrop and on the close button.

  ## Examples

      <.sheet :if={@export_form} id="export-panel" title="Export notes" on_close="close_export">
        ...
        <:footer>...</:footer>
      </.sheet>
  """
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :on_close, :any, required: true
  attr :wide, :boolean, default: false
  slot :desc
  slot :inner_block, required: true
  slot :footer

  def sheet(assigns) do
    ~H"""
    <div id={"#{@id}-wrap"}>
      <div class="overlay-scrim" phx-click={@on_close} aria-hidden="true"></div>
      <aside
        id={@id}
        class={["sheet", @wide && "sheet-wide"]}
        role="dialog"
        aria-modal="true"
        aria-labelledby={"#{@id}-title"}
        phx-window-keydown={@on_close}
        phx-key="Escape"
        phx-mounted={JS.focus_first(to: "##{@id}-body")}
      >
        <header class="sheet-head">
          <div class="min-w-0 flex-1">
            <h2 id={"#{@id}-title"} class="sheet-title">{@title}</h2>
            <p :if={@desc != []} class="sheet-desc">{render_slot(@desc)}</p>
          </div>
          <.button
            variant="ghost"
            size="sm"
            square
            icon="hero-x-mark"
            aria-label="Close"
            phx-click={@on_close}
          />
        </header>
        <div id={"#{@id}-body"} class="sheet-body">
          {render_slot(@inner_block)}
        </div>
        <footer :if={@footer != []} class="sheet-foot">
          {render_slot(@footer)}
        </footer>
      </aside>
    </div>
    """
  end

  @doc """
  A centred confirmation dialog. Render it with `:if`; `on_close` runs on Esc
  and on the backdrop.

  ## Examples

      <.dialog :if={@confirm} id="delete-dialog" title="Delete this note?" on_close="cancel_delete">
        It goes for good.
        <:actions>...</:actions>
      </.dialog>
  """
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :on_close, :any, required: true
  attr :tone, :string, default: "danger", values: ~w(danger warn)
  attr :icon, :string, default: "hero-exclamation-triangle"
  slot :inner_block
  slot :actions, required: true

  def dialog(assigns) do
    ~H"""
    <div
      id={"#{@id}-wrap"}
      class="dialog-wrap"
      phx-remove={JS.hide()}
      phx-window-keydown={@on_close}
      phx-key="Escape"
    >
      <div class="absolute inset-0" phx-click={@on_close} aria-hidden="true"></div>
      <div
        id={@id}
        class="dialog relative"
        role="alertdialog"
        aria-modal="true"
        aria-labelledby={"#{@id}-title"}
        phx-mounted={JS.focus_first(to: "##{@id}-actions")}
      >
        <div class="dialog-body">
          <div class={["dialog-icon", @tone == "warn" && "dialog-icon-warn"]}>
            <.icon name={@icon} />
          </div>
          <div class="min-w-0 flex-1">
            <h2 id={"#{@id}-title"} class="dialog-title">{@title}</h2>
            <div :if={@inner_block != []} class="dialog-text">{render_slot(@inner_block)}</div>
          </div>
        </div>
        <div id={"#{@id}-actions"} class="dialog-foot">
          {render_slot(@actions)}
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Renders a table (Model 2's `.dt`): sticky header, 36px rows, hairlines.

  ## Examples

      <.table id="users" rows={@users}>
        <:col :let={user} label="Username" icon="hero-user">{user.username}</:col>
        <:empty><.empty_state title="No users" /></:empty>
      </.table>
  """
  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :row_id, :any, default: nil, doc: "the function for generating the row id"
  attr :row_click, :any, default: nil, doc: "the function for handling phx-click on each row"

  attr :row_item, :any,
    default: &Function.identity/1,
    doc: "the function for mapping each row before calling the :col and :action slots"

  slot :col, required: true do
    attr :label, :string
    attr :class, :string
    attr :icon, :string
  end

  slot :action, doc: "the slot for showing user actions in the last table column"
  slot :empty, doc: "shown when there are no rows; works with streams too"

  def table(assigns) do
    assigns =
      with %{rows: %Phoenix.LiveView.LiveStream{}} <- assigns do
        assign(assigns, row_id: assigns.row_id || fn {id, _item} -> id end)
      end

    ~H"""
    <div class="dt-wrap">
      <table class="dt">
        <thead>
          <tr>
            <th :for={col <- @col} class={col[:class]}>
              <span class="th-inner">
                <.icon :if={col[:icon]} name={col[:icon]} class="th-icon" />
                {col[:label]}
              </span>
            </th>
            <th :if={@action != []} class="cell-actions"><span class="sr-only">Actions</span></th>
          </tr>
        </thead>
        <tbody id={@id} phx-update={is_struct(@rows, Phoenix.LiveView.LiveStream) && "stream"}>
          <tr :if={@empty != []} id={"#{@id}-empty"} class="hidden only:table-row">
            <td colspan={length(@col) + if(@action != [], do: 1, else: 0)} class="cell-empty">
              {render_slot(@empty)}
            </td>
          </tr>
          <tr
            :for={row <- @rows}
            id={@row_id && @row_id.(row)}
            class={@row_click && "cursor-pointer"}
          >
            <td
              :for={col <- @col}
              phx-click={@row_click && @row_click.(row)}
              class={col[:class]}
            >
              {render_slot(col, @row_item.(row))}
            </td>
            <td :if={@action != []} class="cell-actions">
              <div>
                <%= for action <- @action do %>
                  {render_slot(action, @row_item.(row))}
                <% end %>
              </div>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  @doc """
  Renders a definition list.

  ## Examples

      <.list>
        <:item title="Owner">{@note.owner.username}</:item>
      </.list>
  """
  attr :class, :any, default: nil

  slot :item, required: true do
    attr :title, :string, required: true
  end

  def list(assigns) do
    ~H"""
    <dl class={["dl", @class]}>
      <%= for item <- @item do %>
        <dt>{item.title}</dt>
        <dd>{render_slot(item)}</dd>
      <% end %>
    </dl>
    """
  end

  @doc """
  Renders a [Heroicon](https://heroicons.com), bundled at build time, or one
  of OSNotepad's own icons (`np-` names, such as `np-pin`, in assets/css/app.css).

  ## Examples

      <.icon name="hero-x-mark" />
      <.icon name="hero-arrow-path" class="ml-1 size-3 spin" />
  """
  attr :name, :string, required: true
  attr :class, :any, default: "size-4"

  def icon(%{name: "hero-" <> _} = assigns) do
    ~H"""
    <span class={[@name, @class]} aria-hidden="true" />
    """
  end

  # OSNotepad's own icons (assets/css/app.css), drawn the same way.
  def icon(%{name: "np-" <> _} = assigns) do
    ~H"""
    <span class={[@name, @class]} aria-hidden="true" />
    """
  end

  ## JS Commands

  @doc false
  def show(js \\ %JS{}, selector), do: JS.show(js, to: selector)

  @doc false
  def hide(js \\ %JS{}, selector), do: JS.hide(js, to: selector)

  @doc "Fills in the `%{...}` placeholders of an error message."
  def translate_error({msg, opts}) do
    Enum.reduce(opts, msg, fn {key, value}, acc ->
      String.replace(acc, "%{#{key}}", fn _ -> to_string(value) end)
    end)
  end
end
