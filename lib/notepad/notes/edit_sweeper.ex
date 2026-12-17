defmodule Notepad.Notes.EditSweeper do
  @moduledoc """
  Closes edit sessions nobody has typed in for two minutes, so their activity
  log entry is written even if the editor is left open or the app is closed
  without leaving the note (`Notepad.Notes.close_idle_edits/1`).

  The first sweep runs straight after start, which finishes the sessions a
  crash or power cut left open. Closing a session is safe to run from several
  backends at once: only one of them writes the entry.
  """
  use GenServer
  require Logger

  @every_ms 30_000

  @doc false
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    if Application.get_env(:notepad, :edit_sweeper_enabled, true) do
      send(self(), :sweep)
      {:ok, %{}}
    else
      :ignore
    end
  end

  @impl true
  def handle_info(:sweep, state) do
    try do
      Notepad.Notes.close_idle_edits()
    rescue
      error -> Logger.warning("Closing idle edit sessions failed: " <> Exception.message(error))
    end

    Process.send_after(self(), :sweep, @every_ms)
    {:noreply, state}
  end
end
