defmodule NotepadWeb.Admin.ActivityLive do
  @moduledoc """
  Admin: the activity log (FR-13, FR-14). Read-only; filters live in the URL so
  the browser's back button and a reload keep them.
  """
  use NotepadWeb, :live_view

  alias Notepad.{Accounts, Audit, LocalTime, Money}
  alias Notepad.Audit.Entry

  @filter_keys ~w(user_id action from to)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_user={@current_user}
      active={:activity}
      title="Activity log"
      count={"#{group(@page.total_count)} #{if @page.total_count == 1, do: "entry", else: "entries"}"}
      bare
    >
      <.form for={@filter_form} id="filter-form" phx-change="filter" class="viewbar-row">
        <.input
          field={@filter_form[:user_id]}
          type="select"
          label="Who"
          prompt="Everyone"
          options={Enum.map(@users, &{&1.username, &1.id})}
          wrapper_class="w-40"
        />
        <.input
          field={@filter_form[:action]}
          type="select"
          label="What"
          prompt="Any action"
          options={Enum.map(Entry.actions(), &{action_label(&1), &1})}
          wrapper_class="w-48"
        />
        <.input field={@filter_form[:from]} type="date" label="From" wrapper_class="w-40" />
        <.input field={@filter_form[:to]} type="date" label="To" wrapper_class="w-40" />
        <.button
          :if={@filtered?}
          patch={~p"/admin/activity"}
          variant="ghost"
          icon="hero-x-mark-mini"
          id="clear-filters"
        >
          Clear
        </.button>
        <p class="ml-auto hidden self-center text-[12px] text-ink-3 lg:block">
          <.icon name="hero-lock-closed-mini" class="size-3.5 align-[-2px]" />
          Entries cannot be changed or deleted.
        </p>
      </.form>

      <.table id="entries" rows={@streams.entries}>
        <:col
          :let={{_id, entry}}
          label="When"
          icon="hero-clock"
          class="cell-muted whitespace-nowrap tabular"
        >
          {LocalTime.format(entry.inserted_at)}
        </:col>
        <:col :let={{_id, entry}} label="Who" icon="hero-user" class="whitespace-nowrap">
          <span :if={entry.username} class="inline-flex items-center gap-2">
            <.avatar name={entry.username} size="sm" />
            <span class="font-medium text-ink">{entry.username}</span>
          </span>
          <span :if={!entry.username} class="text-ink-3">system</span>
        </:col>
        <:col :let={{_id, entry}} label="What" class="whitespace-nowrap">
          <.tag color={action_color(entry.action)} dot>{action_label(entry.action)}</.tag>
        </:col>
        <:col :let={{_id, entry}} label="Note" class="cell-id">
          {if entry.note_id, do: "##{entry.note_id}"}
        </:col>
        <:col :let={{_id, entry}} label="Details" class="cell-wrap">
          <.details entry={entry} />
        </:col>
        <:empty>
          <.empty_state icon="hero-funnel" title="Nothing found">
            Nothing in the log matches these filters.
          </.empty_state>
        </:empty>
      </.table>

      <.pager
        page={@page.page}
        total_pages={@page.total_pages}
        path={&log_path(@filters, &1)}
        class="border-t border-line"
      >
        <span id="entry-count" class="tabular text-[12px] text-ink-3">
          {group(@page.total_count)} {if @page.total_count == 1, do: "entry", else: "entries"}
        </span>
      </.pager>
    </Layouts.app>
    """
  end

  attr :entry, Entry, required: true

  defp details(%{entry: %{action: "note_update", details: details}} = assigns) do
    assigns =
      assign(assigns,
        title_now: details["title_now"],
        changes: details |> Map.delete("title_now") |> Enum.sort()
      )

    ~H"""
    <div class="space-y-1 text-[12px]">
      <p :if={@title_now} class="font-medium text-ink">{@title_now}</p>
      <p
        :for={{field, %{"old" => old, "new" => new}} <- @changes}
        class="flex flex-wrap items-center gap-1 text-ink-2"
      >
        <span class="text-ink-3">{field_label(field)}:</span>
        <span class="tabular text-neg line-through decoration-neg/40">{value(field, old)}</span>
        <.icon name="hero-arrow-right-mini" class="size-3.5 text-ink-4" />
        <span class="tabular text-pos">{value(field, new)}</span>
      </p>
    </div>
    """
  end

  defp details(%{entry: %{action: action, details: %{} = details}} = assigns)
       when action in ["note_create", "note_delete"] do
    snapshot = details["new"] || details["old"] || %{}
    assigns = assign(assigns, snapshot: snapshot)

    ~H"""
    <div class="text-[12px] text-ink-2">
      <p class="font-medium text-ink">{@snapshot["title"]}</p>
      <p :if={@snapshot["amount_paise"]} class="tabular">{Money.format(@snapshot["amount_paise"])}</p>
      <p :if={@snapshot["body"] not in [nil, ""]} class="line-clamp-2 text-ink-3">
        {@snapshot["body"]}
      </p>
    </div>
    """
  end

  defp details(assigns) do
    assigns = assign(assigns, :pairs, plain_details(assigns.entry.details))

    ~H"""
    <p class="text-[12px] text-ink-2">
      <span :for={{label, text} <- @pairs} class="mr-3 inline-block">
        <span class="text-ink-3">{label}:</span> {text}
      </span>
    </p>
    """
  end

  defp plain_details(details) when is_map(details) do
    details
    |> Enum.sort()
    |> Enum.map(fn
      {"counts", %{} = counts} ->
        {"rows", counts |> Enum.sort() |> Enum.map_join(", ", fn {t, n} -> "#{n} #{t}" end)}

      {key, value} when is_binary(value) or is_number(value) ->
        {String.replace(key, "_", " "), to_string(value)}

      {key, value} ->
        {String.replace(key, "_", " "), inspect(value)}
    end)
  end

  defp plain_details(_), do: []

  defp field_label("amount_paise"), do: "amount"
  defp field_label(field), do: field

  defp value("amount_paise", nil), do: "none"
  defp value("amount_paise", paise), do: Money.format(paise)
  defp value(_field, nil), do: "(empty)"
  defp value(_field, ""), do: "(empty)"

  defp value(_field, text) when is_binary(text) do
    if String.length(text) > 80, do: String.slice(text, 0, 80) <> "…", else: text
  end

  defp value(_field, other), do: to_string(other)

  defp action_label(action), do: action |> String.replace("_", " ") |> String.capitalize()

  defp action_color(action) do
    cond do
      action in ~w(access_denied sign_in_failed note_delete user_deactivate) -> "red"
      action in ~w(restore password_reset) -> "yellow"
      action in ~w(note_create user_create user_activate setup) -> "green"
      action in ~w(backup export note_update) -> "blue"
      true -> "gray"
    end
  end

  @impl true
  def mount(_params, _session, socket) do
    users =
      case Accounts.list_users(socket.assigns.current_user) do
        {:ok, users} -> users
        {:error, _} -> []
      end

    {:ok, assign(socket, page_title: "Activity log", users: users)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters = params |> Map.take(@filter_keys) |> Map.reject(fn {_k, v} -> v in [nil, ""] end)

    case Audit.list(socket.assigns.current_user, Map.put(filters, "page", params["page"])) do
      {:ok, page} ->
        {:noreply,
         socket
         |> assign(
           filters: filters,
           filtered?: filters != %{},
           filter_form: to_form(filters, as: :filter),
           page: Map.delete(page, :entries)
         )
         |> stream(:entries, page.entries, reset: true)}

      {:error, :forbidden} ->
        {:noreply,
         socket |> put_flash(:error, "That page is for Admins only.") |> push_navigate(to: ~p"/")}
    end
  end

  @impl true
  def handle_event("filter", %{"filter" => params}, socket) do
    filters = params |> Map.take(@filter_keys) |> Map.reject(fn {_k, v} -> v in [nil, ""] end)
    {:noreply, push_patch(socket, to: log_path(filters, 1), replace: true)}
  end

  defp group(n), do: n |> Integer.to_string() |> NotepadWeb.NotesLive.Editor.group()

  defp log_path(filters, page) do
    query = if page > 1, do: Map.put(filters, "page", page), else: filters
    if query == %{}, do: ~p"/admin/activity", else: ~p"/admin/activity?#{query}"
  end
end
