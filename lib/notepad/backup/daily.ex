defmodule Notepad.Backup.Daily do
  @moduledoc """
  Makes one automatic backup per day and keeps the newest 7 (FR-16).

  It checks shortly after start-up and then every hour, so a PC that is only
  switched on for part of the day still gets its backup. When several OS users
  have the app open at once (each with its own backend), a row in the
  `settings` table decides which one makes the day's backup.
  """
  use GenServer
  require Logger
  import Ecto.Query
  alias Notepad.{Backup, LocalTime, Repo, Setting}

  @key "last_auto_backup_date"
  @first_check_ms 60_000
  @check_every_ms 60 * 60_000

  @doc false
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    if Application.get_env(:notepad, :auto_backup_enabled, true) do
      Process.send_after(self(), :check, @first_check_ms)
      {:ok, %{}}
    else
      :ignore
    end
  end

  @impl true
  def handle_info(:check, state) do
    run()
    Process.send_after(self(), :check, @check_every_ms)
    {:noreply, state}
  end

  @doc """
  Makes today's backup if no backend has made it yet. Returns `{:ok, path}`,
  `:already_done` or `{:error, reason}`.
  """
  @spec run(Date.t()) :: {:ok, String.t()} | :already_done | {:error, term()}
  def run(today \\ LocalTime.today()) do
    today = Date.to_iso8601(today)

    case claim(today) do
      :claimed ->
        dir = Backup.auto_dir()

        with :ok <- File.mkdir_p(dir),
             {:ok, %{path: path}} <- Backup.create(:system, dir) do
          Backup.prune(dir, Application.fetch_env!(:notepad, :auto_backup_keep))
          {:ok, path}
        else
          error ->
            Logger.error("automatic backup failed: #{inspect(error)}")
            # Let the next hourly check try again.
            Repo.delete_all(from(s in Setting, where: s.key == @key and s.value == ^today))
            {:error, error}
        end

      :already_done ->
        :already_done
    end
  end

  defp claim(today) do
    {:ok, result} =
      Repo.transaction(fn ->
        case Repo.get(Setting, @key) do
          %Setting{value: ^today} ->
            :already_done

          existing ->
            (existing || %Setting{key: @key})
            |> Ecto.Changeset.change(value: today, updated_at: DateTime.utc_now())
            |> Repo.insert_or_update!()

            :claimed
        end
      end)

    result
  end
end
