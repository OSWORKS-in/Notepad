defmodule NotepadWeb.Admin.ActivityLive do
  @moduledoc """
  Admin: the activity log (FR-13, FR-14). Read-only; filters live in the URL so
  the browser's back button and a reload keep them.

  Every autosave is its own `note_update` entry (FR-12). The saves of one edit
  session are shown as one row: each field's value before the session's first
  change to it and after its last, the session's times and how many saves it
  took.
  """
  use NotepadWeb, :live_view

  on_mount {NotepadWeb.UserAuth, :admin_only}

  alias Notepad.{Accounts, Audit, LocalTime, Money}
  alias Notepad.Audit.Entry

  @filter_keys ~w(user_id action from to)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_user={@current_user}
      reminder={@registration_reminder}
      verified={@recovery_verified}
      active={:activity}
      title="Activity log"
      count={"#{group(@page.total_count)} #{if @page.total_count == 1, do: "entry", else: "entries"}"}
      bare
    >
      <%!-- The filters, the column headings and the pager stay put; only the rows scroll. --%>
      <div id="activity-view" class="log-view">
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

        <.table id="entries" rows={@streams.entries} valign="top">
          <:col :let={{_id, entry}} label="When" class="w-[150px] cell-muted tabular">
            <span title={LocalTime.format(entry.inserted_at)}>
              {LocalTime.friendly(entry.inserted_at)}
            </span>
          </:col>
          <:col :let={{_id, entry}} label="Who" class="w-[170px] whitespace-nowrap">
            <span class="inline-flex items-center gap-2 align-top">
              <%= if entry.username && entry.username != "system" do %>
                <.avatar name={entry.username} size="sm" />
                <span class="font-medium text-ink">{entry.username}</span>
              <% else %>
                <span class="avatar avatar-sm avatar-c7" aria-hidden="true">
                  <.icon name="hero-cog-6-tooth-micro" class="size-3" />
                </span>
                <span class="text-ink-3">System</span>
              <% end %>
            </span>
          </:col>
          <:col :let={{_id, entry}} label="What" class="w-[150px] whitespace-nowrap">
            <.tag color={action_color(entry.action)} dot>{action_label(entry.action)}</.tag>
          </:col>
          <:col :let={{_id, entry}} label="Note" class="w-[72px] cell-num text-ink-3">
            <span :if={entry.note_id} class="text-[12px]">#{entry.note_id}</span>
            <span :if={!entry.note_id} class="text-ink-4">–</span>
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
      </div>
    </Layouts.app>
    """
  end

  attr :entry, Entry, required: true

  defp details(%{entry: %{action: "note_update", details: details}} = assigns) do
    assigns =
      assign(assigns,
        title_now: details["title_now"],
        session: session_text(details["session"]),
        saves: details["saves"],
        format_only: details["format_only"] == true,
        net_unchanged: details["net_unchanged"] == true,
        restored: restored_text(details["restored_from"]),
        # Only which fields changed: the old and new text stay in the stored
        # entry (FR-13) but are not shown.
        changed:
          details
          |> Map.drop(~w(title_now session saves format_only net_unchanged restored_from))
          |> Map.keys()
          |> Enum.sort()
          |> Enum.map(&changed_label/1)
      )

    ~H"""
    <div class="log-details">
      <p :if={@title_now} class="font-medium text-ink">{@title_now}</p>
      <p :if={@session || @format_only || @net_unchanged || @restored} class="log-note">
        <span :if={@session} class="log-session">
          <.icon name="hero-clock-micro" class="size-3 text-ink-4" /> {@session}
          <span :if={@saves && @saves > 1} class="log-saves">· {@saves} saves</span>
        </span>
        <span :if={@format_only}>
          <.tag color="gray">Formatting only</.tag>
        </span>
        <span :if={@net_unchanged}>
          <.tag color="gray">Changed back</.tag>
        </span>
        <span :if={@restored} class="log-session">
          <.icon name="hero-arrow-uturn-left-micro" class="size-3 text-ink-4" /> {@restored}
        </span>
      </p>
      <p :if={@changed != []} class="log-changed">
        <span class="text-ink-3">Changed:</span>
        <span :for={label <- @changed} class="log-field">{label}</span>
      </p>
    </div>
    """
  end

  defp details(%{entry: %{action: action, details: %{} = details}} = assigns)
       when action in ["note_create", "note_import", "note_delete"] do
    snapshot = details["new"] || details["old"] || %{}
    file = details["file"]

    preview =
      Enum.reject(
        [
          snapshot["amount_paise"] && Money.format(snapshot["amount_paise"]),
          snapshot["body"]
        ],
        &(&1 in [nil, ""])
      )

    assigns = assign(assigns, snapshot: snapshot, preview: preview, file: file)

    ~H"""
    <div class="log-details">
      <p class="font-medium text-ink">{@snapshot["title"]}</p>
      <p :if={@file} class="log-note">
        <span class="log-session">
          <.icon name="hero-arrow-up-tray-micro" class="size-3 text-ink-4" /> From {@file}
        </span>
      </p>
      <p :if={@preview != []} class="line-clamp-1 text-ink-3">
        <%= for {part, i} <- Enum.with_index(@preview) do %>
          <span :if={i > 0} class="text-ink-4"> · </span>{part}
        <% end %>
      </p>
    </div>
    """
  end

  # A profile change: each field the user changed, old value to new.
  defp details(%{entry: %{action: "profile_update", details: %{} = details}} = assigns) do
    assigns =
      assign(
        assigns,
        :changes,
        for({field, %{"old" => _, "new" => _} = c} <- details, do: {field, c})
      )

    ~H"""
    <dl class="log-details log-changes">
      <%= for {field, %{"old" => old, "new" => new}} <- Enum.sort_by(@changes, &profile_order/1) do %>
        <dt>{profile_label(field)}</dt>
        <dd>
          <span class="text-neg line-through decoration-neg/40">{profile_value(field, old)}</span>
          <.icon name="hero-arrow-right-micro" class="mx-1 size-3 align-[-1px] text-ink-4" />
          <span class="text-pos">{profile_value(field, new)}</span>
        </dd>
      <% end %>
    </dl>
    """
  end

  defp details(%{entry: %{action: "photo_change", details: %{} = details}} = assigns) do
    assigns =
      assign(assigns,
        text:
          case details do
            %{"photo" => "added", "bytes" => bytes} when is_integer(bytes) ->
              "Added a new photo (#{max(div(bytes + 1023, 1024), 1)} KB)"

            %{"photo" => "added"} ->
              "Added a new photo"

            %{"photo" => "removed"} ->
              "Removed the photo"

            _ ->
              nil
          end
      )

    ~H"""
    <p :if={@text} class="log-details text-ink-2">{@text}</p>
    """
  end

  defp details(assigns) do
    assigns = assign(assigns, :pairs, plain_details(assigns.entry.details))

    ~H"""
    <div class="log-details flex flex-wrap gap-x-4">
      <span :for={{label, text} <- @pairs} class="min-w-0">
        <span class="text-ink-3">{label}</span>
        <span class="text-ink-2">{text}</span>
      </span>
    </div>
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

  # One autosave session, for example "Editing 10:02 – 10:14".
  defp session_text(%{"from" => from, "to" => to}) do
    with {:ok, from, _} <- DateTime.from_iso8601(from),
         {:ok, to, _} <- DateTime.from_iso8601(to) do
      from_text = hhmm(from)
      to_text = hhmm(to)

      if from_text == to_text,
        do: "Edited at #{from_text}",
        else: "Editing #{from_text} – #{to_text}"
    else
      _ -> nil
    end
  end

  defp session_text(_), do: nil

  defp hhmm(utc), do: utc |> LocalTime.to_local() |> Calendar.strftime("%H:%M")

  defp restored_text(%{"by" => by, "at" => at}) do
    case DateTime.from_iso8601(at) do
      {:ok, at, _} -> "Restored the version #{by} saved #{LocalTime.format(at)}"
      _ -> "Restored an earlier version"
    end
  end

  defp restored_text(%{}), do: "Restored an earlier version"
  defp restored_text(_), do: nil

  defp field_label("amount_paise"), do: "amount"
  defp field_label(field), do: field

  defp changed_label(field), do: field |> field_label() |> String.capitalize()

  defp value("amount_paise", nil), do: "none"
  defp value("amount_paise", paise), do: Money.format(paise)
  defp value(_field, nil), do: "(empty)"
  defp value(_field, ""), do: "(empty)"

  defp value(_field, text) when is_binary(text) do
    if String.length(text) > 80, do: String.slice(text, 0, 80) <> "…", else: text
  end

  defp value(_field, other), do: to_string(other)

  @profile_fields ~w(first_name last_name display_as email phone bio)

  defp profile_order({field, _}), do: Enum.find_index(@profile_fields, &(&1 == field)) || 99

  defp profile_label("display_as"), do: "show name as"
  defp profile_label(field), do: String.replace(field, "_", " ")

  defp profile_value("display_as", "username"), do: "username"
  defp profile_value("display_as", "first"), do: "first name"
  defp profile_value("display_as", "full"), do: "first and last name"
  defp profile_value(field, value), do: value(field, value)

  defp action_label(action), do: action |> String.replace("_", " ") |> String.capitalize()

  defp action_color(action) do
    cond do
      action in ~w(access_denied sign_in_failed note_delete user_deactivate recovery_key_failed) ->
        "red"

      action in ~w(restore password_reset admin_recovery recovery_key_used recovery_key_sent) ->
        "yellow"

      action in ~w(note_create note_import user_create user_activate setup registration_completed) ->
        "green"

      action in ~w(backup export note_update) ->
        "blue"

      true ->
        "gray"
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
         |> stream(:entries, fold_sessions(page.entries), reset: true)}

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

  # The page's entries (newest first) as rows: the saves of one edit session
  # become one row, where its newest save is.
  defp fold_sessions(entries) do
    sessions = entries |> Enum.filter(& &1.session_id) |> Enum.group_by(& &1.session_id)

    entries
    |> Enum.flat_map_reduce(MapSet.new(), fn
      %Entry{session_id: nil} = entry, seen ->
        {[entry], seen}

      %Entry{session_id: id}, seen ->
        if MapSet.member?(seen, id),
          do: {[], seen},
          else: {[fold(Map.fetch!(sessions, id))], MapSet.put(seen, id)}
    end)
    |> elem(0)
  end

  # One row for a session's saves, newest first.
  defp fold([newest | _] = saves) do
    oldest = List.last(saves)

    changes =
      saves
      |> Enum.reverse()
      |> Enum.flat_map(&Map.take(&1.details, ~w(title body amount_paise)))
      |> Enum.reduce(%{}, fn {field, %{"old" => old, "new" => new}}, acc ->
        Map.update(acc, field, %{"old" => old, "new" => new}, &Map.put(&1, "new", new))
      end)
      |> Map.reject(fn {_field, %{"old" => old, "new" => new}} -> old == new end)

    details =
      changes
      |> Map.merge(%{
        "title_now" => newest.details["title_now"],
        "saves" => length(saves),
        "session" => %{
          "from" => DateTime.to_iso8601(oldest.inserted_at),
          "to" => DateTime.to_iso8601(newest.inserted_at)
        }
      })
      |> Map.merge(
        cond do
          changes != %{} -> %{}
          Enum.all?(saves, &(&1.details["format_only"] == true)) -> %{"format_only" => true}
          true -> %{"net_unchanged" => true}
        end
      )

    %{newest | details: details}
  end

  defp log_path(filters, page) do
    query = if page > 1, do: Map.put(filters, "page", page), else: filters
    if query == %{}, do: ~p"/admin/activity", else: ~p"/admin/activity?#{query}"
  end
end
