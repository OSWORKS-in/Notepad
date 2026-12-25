defmodule NotepadWeb.Admin.BackupLive do
  @moduledoc """
  Admin: back up now, see the automatic backups, and restore (FR-15 to FR-17).

  Restore is a three-step flow so nobody does it by accident: choose a file, the
  app checks the whole file and shows what is in it, then the Admin types
  RESTORE to confirm. A backup with a password asks for it in step two.

  The passwords typed here are not kept with the forms. The one a restore still
  needs waits inside a function, so it cannot end up in a crash report.
  """
  use NotepadWeb, :live_view

  on_mount {NotepadWeb.UserAuth, :admin_only}

  alias Notepad.{Audit, Backup, Drives, LocalTime}
  alias Notepad.Backup.Crypt

  # The Last backup tile turns amber when the newest backup is older than this.
  @stale_after_hours 48

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_user={@current_user}
      reminder={@registration_reminder}
      verified={@recovery_verified}
      active={:backup}
      title="Backup and restore"
      wide
    >
      <p class="page-intro">
        A backup is one file holding all users, notes and the activity log.
        Keep a recent one on a USB drive, away from this computer.
      </p>

      <div id="backup-status" class="stat-row mb-2">
        <.stat_tile
          id="stat-last-backup"
          icon="hero-clock"
          label="Last backup"
          tone={if @status.stale?, do: "warn", else: "brand"}
        >
          <%= if @status.last do %>
            <span title={LocalTime.format(@status.last.at)}>
              {LocalTime.friendly(@status.last.at)}
            </span>
          <% else %>
            Never
          <% end %>
          <:sub>
            <%= cond do %>
              <% is_nil(@status.last) -> %>
                Make one with Back up now
              <% @status.last.by == "system" -> %>
                Automatic, the daily backup
              <% true -> %>
                By {@status.last.by}, to {@status.last.folder}
            <% end %>
          </:sub>
        </.stat_tile>
        <.stat_tile id="stat-auto" icon="hero-calendar-days" label="Automatic backups">
          {@auto_count} of {@keep} kept
          <:sub>One a day, the oldest removed first</:sub>
        </.stat_tile>
        <.stat_tile id="stat-data" icon="hero-circle-stack" label="In the database now">
          {group(@status.counts["notes"])} {plural("note", @status.counts["notes"])}
          <:sub>
            {group(@status.counts["users"])} {plural("user", @status.counts["users"])} · {group(
              @status.counts["activity_log"]
            )} {plural("log entry", @status.counts["activity_log"])}
          </:sub>
        </.stat_tile>
      </div>

      <div class="grid gap-2 lg:grid-cols-2">
        <%!-- Back up now --%>
        <.card id="backup-panel" icon="hero-arrow-down-tray" title="Back up now">
          <:desc>Plug in a USB drive and pick it below.</:desc>
          <.form for={@backup_form} id="backup-form" phx-submit="backup" phx-change="backup_change">
            <.path_picker field={@backup_form[:folder]} label="Save in folder" drives={@drives} />
            <%= if @backup_form[:no_password].value == "true" do %>
              <div id="backup-open-warning" class="callout callout-warn mb-3">
                <.icon name="hero-exclamation-triangle" class="callout-icon" />
                <p>
                  Without a password, anyone who gets this file can read every note, picture and
                  user in it.
                </p>
              </div>
            <% else %>
              <%!-- New IDs after each backup: the browser then shows new, empty fields. --%>
              <div id={"backup-password-#{@password_round}"}>
                <.input
                  field={@backup_form[:password]}
                  id={"backup_password_#{@password_round}"}
                  type="password"
                  label="Password for this backup"
                  icon="hero-key"
                  value=""
                  autocomplete="new-password"
                />
                <.input
                  field={@backup_form[:password_repeat]}
                  id={"backup_password_repeat_#{@password_round}"}
                  type="password"
                  label="Type the password again"
                  icon="hero-key"
                  value=""
                  autocomplete="new-password"
                  hint="Keep it safe. If it is forgotten, nobody can open this backup."
                />
              </div>
            <% end %>
            <.input
              field={@backup_form[:no_password]}
              type="checkbox"
              label="Save without a password"
            />
            <.button
              type="submit"
              variant="primary"
              id="backup-now"
              disabled={@backing_up}
              icon={!@backing_up && "hero-arrow-down-tray"}
              class="btn-block"
            >
              <%= if @backing_up do %>
                <.icon name="hero-arrow-path" class="spin" /> Making backup…
              <% else %>
                Make backup
              <% end %>
            </.button>
          </.form>

          <div :if={@last_backup} id="backup-done" class="callout callout-success mt-2">
            <.icon name="hero-check-circle" class="callout-icon" />
            <div class="min-w-0">
              <p class="callout-title">Backup saved</p>
              <p class="mt-1 font-mono text-[11.5px] break-all">{@last_backup.path}</p>
              <p class="mt-1">{counts_text(@last_backup.counts)}</p>
            </div>
          </div>
        </.card>

        <%!-- Restore --%>
        <.card id="restore-panel" icon="hero-arrow-uturn-left" tone="warn" title="Restore">
          <:desc>Put all data back to how it was in a backup.</:desc>
          <%= if @restoring do %>
            <div id="restore-running" class="flex flex-col items-center py-8 text-center">
              <.icon name="hero-arrow-path" class="spin mb-3 size-8 text-brand" />
              <p class="font-medium text-ink">Restoring…</p>
              <p class="text-ink-3">Please wait and do not close OSNotepad.</p>
            </div>
          <% else %>
            <.form
              for={@restore_form}
              id="restore-form"
              phx-submit="check_file"
              phx-change="restore_change"
            >
              <.path_picker
                field={@restore_form[:file]}
                label="Backup file"
                kind="file"
                drives={@drives}
                placeholder={Drives.example_path()}
              />
              <.input
                :if={@restore_locked?}
                field={@restore_form[:password]}
                type="password"
                label="This backup has a password"
                icon="hero-key"
                value=""
                autocomplete="off"
                phx-mounted={JS.focus()}
                hint="Type the password that was chosen when it was made."
              />
              <.button
                type="submit"
                id="check-file"
                disabled={@checking}
                icon={!@checking && "hero-shield-check"}
                class="btn-block"
              >
                <%= if @checking do %>
                  <.icon name="hero-arrow-path" class="spin" /> Checking the file…
                <% else %>
                  Check this file
                <% end %>
              </.button>
            </.form>
          <% end %>
        </.card>
      </div>

      <%!-- Automatic backups --%>
      <.card
        id="auto-panel"
        icon="hero-calendar-days"
        title="Automatic backups"
        class="mt-2 [&>.card-body]:p-0"
      >
        <:desc>
          One a day, the last {@keep} kept, without a password, in
          <span class="font-mono text-[11.5px] break-all">{@auto_dir}</span>
        </:desc>
        <.table id="auto-backups" rows={@streams.auto_backups}>
          <:col :let={{_id, file}} label="File">
            <span class="font-mono text-[12px] text-ink-2">{file.name}</span>
          </:col>
          <:col :let={{_id, file}} label="Saved" class="w-[200px] cell-muted">
            <span title={LocalTime.format(file.modified)}>{LocalTime.friendly(file.modified)}</span>
          </:col>
          <:col :let={{_id, file}} label="Size" class="w-[120px] cell-num text-ink-3">
            {size_text(file.size)}
          </:col>
          <:action :let={{_id, file}}>
            <.button
              :if={!@restore_info and !@restoring}
              size="sm"
              variant="ghost"
              icon="hero-arrow-uturn-left"
              phx-click="pick_auto"
              phx-value-name={file.name}
              id={"pick-#{file.id}"}
            >
              Restore…
            </.button>
          </:action>
          <:empty>No automatic backups yet. The first one is made within an hour of starting.</:empty>
        </.table>
      </.card>

      <%!-- Step 3: confirm the restore --%>
      <.dialog
        :if={@restore_info && !@restoring}
        id="restore-confirm"
        title="Restore this backup?"
        tone="warn"
        on_close="cancel_restore"
      >
        <dl class="dl my-2">
          <dt>File</dt>
          <dd class="font-mono text-[11.5px] break-all">{@restore_info.path}</dd>
          <dt>Made</dt>
          <dd>{created_text(@restore_info.created_at)}</dd>
          <dt>Holds</dt>
          <dd>{counts_text(@restore_info.counts)}</dd>
        </dl>

        <div class="callout callout-warn my-3">
          <.icon name="hero-exclamation-triangle" class="callout-icon" />
          <div>
            <p class="callout-title">This replaces everything</p>
            <ul class="mt-1 list-disc space-y-0.5 pl-4">
              <li>All notes, users and the log go back to how they were in this file.</li>
              <li>Work done after the backup is lost.</li>
              <li>Everyone, you included, is signed out.</li>
              <li>A copy of the data as it is now is saved first, just in case.</li>
            </ul>
          </div>
        </div>

        <.form
          for={@confirm_form}
          id="restore-confirm-form"
          phx-change="confirm_change"
          phx-submit="restore"
        >
          <.input
            field={@confirm_form[:word]}
            label="Type RESTORE to confirm"
            autocomplete="off"
            spellcheck="false"
            wrapper_class="mb-0!"
            class="input input-mono"
          />
        </.form>
        <:actions>
          <.button phx-click="cancel_restore" id="cancel-restore">Cancel</.button>
          <.button
            type="submit"
            form="restore-confirm-form"
            variant="danger"
            id="restore-now"
            disabled={@confirm_form[:word].value != "RESTORE"}
          >
            Restore
          </.button>
        </:actions>
      </.dialog>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    drives = Drives.list()

    {:ok,
     socket
     |> assign(
       page_title: "Backup",
       drives: drives,
       backup_form: to_form(%{"folder" => default_folder(drives)}, as: :backup),
       password_round: 0,
       restore_form: to_form(%{"file" => ""}, as: :restore),
       confirm_form: to_form(%{"word" => ""}, as: :confirm),
       backing_up: false,
       checking: false,
       restoring: false,
       restore_info: nil,
       restore_locked?: false,
       restore_password: nil,
       last_backup: nil,
       keep: Application.fetch_env!(:notepad, :auto_backup_keep),
       auto_dir: Backup.auto_dir()
     )
     |> load_auto_backups()
     |> load_status()}
  end

  ## Back up

  @impl true
  def handle_event("backup_change", %{"backup" => params}, socket) do
    {:noreply, assign(socket, backup_form: backup_form(params), drives: Drives.list())}
  end

  def handle_event("backup", %{"backup" => params}, socket) do
    with false <- socket.assigns.backing_up,
         {:ok, password} <- backup_password(params) do
      user = socket.assigns.current_user
      folder = typed_path(params["folder"])

      {:noreply,
       socket
       |> assign(backing_up: true, last_backup: nil, backup_form: backup_form(params))
       |> start_async(:backup, fn -> Backup.create(user, folder, password) end)}
    else
      true ->
        {:noreply, socket}

      {:error, {field, message}} ->
        {:noreply, assign(socket, backup_form: backup_form(params, [{field, {message, []}}]))}
    end
  end

  ## Restore: choose and check a file

  def handle_event("restore_change", %{"restore" => params}, socket) do
    same? = params["file"] == socket.assigns.restore_form.params["file"]

    {:noreply,
     assign(socket,
       restore_form: restore_form(params["file"]),
       restore_locked?: same? and socket.assigns.restore_locked?,
       drives: Drives.list()
     )}
  end

  def handle_event("check_file", %{"restore" => %{"file" => path} = params}, socket) do
    socket
    |> assign(restore_form: restore_form(path))
    |> check(typed_path(path), params["password"])
  end

  def handle_event("pick_auto", %{"name" => name}, socket) do
    # Only names from the list are accepted, so this cannot point outside the folder.
    case Enum.find(Backup.list_backups(Backup.auto_dir()), &(&1.name == name)) do
      nil ->
        {:noreply, put_flash(socket, :error, "That backup is no longer there.")}

      file ->
        socket
        |> assign(restore_form: restore_form(file.path), restore_locked?: false)
        |> check(file.path, nil)
    end
  end

  def handle_event("cancel_restore", _params, socket) do
    {:noreply,
     socket
     |> assign(
       restore_info: nil,
       restore_password: nil,
       confirm_form: to_form(%{"word" => ""}, as: :confirm)
     )
     |> load_auto_backups()}
  end

  ## Restore: confirm and run

  def handle_event("confirm_change", %{"confirm" => params}, socket) do
    {:noreply, assign(socket, confirm_form: to_form(params, as: :confirm))}
  end

  def handle_event("restore", %{"confirm" => %{"word" => "RESTORE"}}, socket) do
    case socket.assigns do
      %{restoring: false, restore_info: %{path: path}, restore_password: password} ->
        user = socket.assigns.current_user

        {:noreply,
         socket
         |> assign(restoring: true)
         |> load_auto_backups()
         |> start_async(:restore, fn -> Backup.restore(user, path, password.()) end)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("restore", _params, socket) do
    {:noreply, put_flash(socket, :error, "Type RESTORE in capital letters to confirm.")}
  end

  defp check(socket, path, password) do
    {:noreply,
     socket
     |> assign(checking: true, restore_password: fn -> password end)
     |> start_async(:check, fn -> Backup.inspect_file(path, password) end)}
  end

  # The forms never hold a password: what was typed stays in its field only.
  defp backup_form(params, errors \\ []) do
    blank = params |> Map.take(["password", "password_repeat"]) |> Map.new(&{elem(&1, 0), ""})
    params |> Map.merge(blank) |> to_form(as: :backup, errors: errors)
  end

  defp restore_form(file), do: to_form(%{"file" => file}, as: :restore)

  defp backup_password(%{"no_password" => "true"}), do: {:ok, nil}

  defp backup_password(params) do
    with :ok <- Crypt.check_new_password(params["password"], params["password_repeat"]),
         do: {:ok, params["password"]}
  end

  ## Results

  @impl true
  def handle_async(:backup, {:ok, {:ok, result}}, socket) do
    {:noreply,
     socket
     |> assign(backing_up: false, last_backup: result)
     |> update(:password_round, &(&1 + 1))
     |> put_flash(:info, "Backup saved.")
     |> load_auto_backups()
     |> load_status()}
  end

  def handle_async(:backup, {:ok, {:error, reason}}, socket) do
    {:noreply, socket |> assign(backing_up: false) |> put_flash(:error, error_text(reason))}
  end

  def handle_async(:backup, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(backing_up: false)
     |> put_flash(:error, "The backup failed. Nothing was saved.")}
  end

  def handle_async(:check, {:ok, {:ok, info}}, socket) do
    {:noreply, socket |> assign(checking: false, restore_info: info) |> load_auto_backups()}
  end

  def handle_async(:check, {:ok, {:error, :password_needed}}, socket) do
    {:noreply, assign(socket, checking: false, restore_locked?: true)}
  end

  def handle_async(:check, {:ok, {:error, message}}, socket) do
    {:noreply, socket |> assign(checking: false) |> put_flash(:error, message)}
  end

  def handle_async(:check, {:exit, _reason}, socket) do
    {:noreply,
     socket |> assign(checking: false) |> put_flash(:error, "That file could not be read.")}
  end

  def handle_async(:restore, {:ok, {:ok, %{pre_restore_path: pre} = result}}, socket) do
    {:noreply,
     socket
     |> put_flash(
       :info,
       "Restore finished. Everyone has been signed out; please sign in again. " <>
         "The data from before the restore was saved as #{Path.basename(pre)}." <>
         registration_text(result.registration)
     )
     |> redirect(to: ~p"/login")}
  end

  def handle_async(:restore, {:ok, {:error, reason}}, socket) do
    {:noreply,
     socket
     |> assign(restoring: false)
     |> put_flash(:error, error_text(reason) <> " Your data has not been changed.")
     |> load_auto_backups()}
  end

  def handle_async(:restore, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(restoring: false)
     |> put_flash(:error, "The restore failed. Your data has not been changed.")
     |> load_auto_backups()}
  end

  ## Helpers

  defp load_auto_backups(socket) do
    files =
      Backup.auto_dir()
      |> Backup.list_backups()
      |> Enum.map(
        &Map.put(&1, :id, &1.name |> Path.rootname() |> String.replace(~r/[^A-Za-z0-9_-]/, "-"))
      )

    socket
    |> assign(:auto_count, length(files))
    |> assign(:newest_auto, List.first(files))
    |> stream(:auto_backups, files, reset: true)
  end

  defp load_status(socket) do
    actor = socket.assigns.current_user

    with {:ok, entry} <- Audit.last_entry(actor, "backup"),
         {:ok, counts} <- Backup.current_counts(actor) do
      last = newest(from_entry(entry), from_file(socket.assigns[:newest_auto]))

      stale? =
        is_nil(last) or DateTime.diff(DateTime.utc_now(), last.at, :hour) >= @stale_after_hours

      assign(socket, :status, %{last: last, stale?: stale?, counts: counts})
    else
      {:error, :forbidden} ->
        socket
        |> assign(:status, %{last: nil, stale?: false, counts: %{}})
        |> put_flash(:error, "That page is for Admins only.")
        |> push_navigate(to: ~p"/")
    end
  end

  # The last backup is the newer of the logged one and the newest automatic
  # file, so the tile stays right after a restore brings back an older log.
  defp from_entry(nil), do: nil

  defp from_entry(entry),
    do: %{at: entry.inserted_at, by: entry.username, folder: entry.details["folder"]}

  defp from_file(nil), do: nil
  defp from_file(file), do: %{at: file.modified, by: "system", folder: Path.dirname(file.path)}

  defp newest(nil, b), do: b
  defp newest(a, nil), do: a
  defp newest(a, b), do: if(DateTime.compare(a.at, b.at) == :lt, do: b, else: a)

  defp group(nil), do: "0"
  defp group(n), do: n |> Integer.to_string() |> NotepadWeb.NotesLive.Editor.group()

  defp default_folder([%{path: path} | _]), do: path
  defp default_folder([]), do: Drives.home() || ""

  defp registration_text(:removed) do
    " The registration of this computer has ended, because the Admin who made it is not in " <>
      "the backup. An Admin can register again under Account."
  end

  defp registration_text(_kept_or_none), do: ""

  defp error_text(:forbidden), do: "Only Admins can do that."
  defp error_text(message) when is_binary(message), do: message
  defp error_text(_), do: "Something went wrong."

  defp counts_text(counts) when is_map(counts) do
    [
      {"users", "user"},
      {"notes", "note"},
      {"note_assets", "image"},
      {"activity_log", "log entry"}
    ]
    |> Enum.map_join(", ", fn {key, word} ->
      n = Map.get(counts, key, 0)
      "#{n} #{plural(word, n)}"
    end)
  end

  defp counts_text(_), do: ""

  defp plural(word, nil), do: plural(word, 0)
  defp plural("log entry", 1), do: "log entry"
  defp plural("log entry", _), do: "log entries"
  defp plural(word, 1), do: word
  defp plural(word, _), do: word <> "s"

  defp created_text(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} -> LocalTime.format(dt)
      _ -> iso
    end
  end

  defp created_text(_), do: "unknown"

  defp size_text(bytes) when bytes < 1024, do: "#{bytes} B"
  defp size_text(bytes) when bytes < 1024 * 1024, do: "#{Float.round(bytes / 1024, 1)} KB"
  defp size_text(bytes), do: "#{Float.round(bytes / (1024 * 1024), 1)} MB"
end
