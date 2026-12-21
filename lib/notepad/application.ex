defmodule Notepad.Application do
  @moduledoc false

  use Application
  require Logger

  @impl true
  def start(_type, _args) do
    # The installed app's warning and error log file (config/runtime.exs).
    Logger.add_handlers(:notepad)
    NotepadWeb.DesktopGuard.setup()
    # Before the Repo opens the file, so SQLite does not create it as 0640.
    Notepad.DataFiles.prepare_installed()
    # Migrations run on start only inside a release (the installed app).
    if System.get_env("RELEASE_NAME"), do: Notepad.Repo.migrate()

    children = [
      NotepadWeb.Telemetry,
      Notepad.Repo,
      {Phoenix.PubSub, name: Notepad.PubSub},
      {Task.Supervisor, name: Notepad.TaskSupervisor},
      Notepad.Backup.Daily,
      Notepad.Notes.EditSweeper,
      # Sends a recovery key still owed by email, once, then exits (CR-C4).
      {Task, &flush_registration_outbox/0},
      # Talks to the Tauri shell when started from it; does nothing otherwise.
      {ElixirKit.PubSub,
       connect: System.get_env("ELIXIRKIT_PUBSUB") || :ignore, on_exit: fn -> System.stop() end},
      NotepadWeb.Endpoint,
      # Last, so the endpoint is already listening when the shell hears "ready".
      Notepad.Desktop
    ]

    opts = [strategy: :one_for_one, name: Notepad.Supervisor]
    Supervisor.start_link(children, opts)
  end

  defp flush_registration_outbox do
    if Application.get_env(:notepad, :registration_flush_on_start, true) and
         Notepad.Registration.outbox?() do
      Notepad.Registration.flush_outbox()
    end
  end

  @impl true
  def config_change(changed, _new, removed) do
    NotepadWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
