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

    children = [
      NotepadWeb.Telemetry,
      Notepad.Repo,
      {Ecto.Migrator,
       repos: Application.fetch_env!(:notepad, :ecto_repos), skip: skip_migrations?()},
      {Phoenix.PubSub, name: Notepad.PubSub},
      {Task.Supervisor, name: Notepad.TaskSupervisor},
      Notepad.Backup.Daily,
      Notepad.Notes.EditSweeper,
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

  @impl true
  def config_change(changed, _new, removed) do
    NotepadWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  # Migrations run on start only inside a release (the installed app).
  defp skip_migrations?() do
    System.get_env("RELEASE_NAME") == nil
  end
end
