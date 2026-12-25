defmodule Notepad.Backup.Daily do
  @moduledoc """
  Makes one automatic backup per day and keeps the newest 7 (FR-16).

  It checks shortly after start-up and then every hour, so a PC that is only
  switched on for part of the day still gets its backup.

  Two rows in the `settings` table keep this right when several OS users have the
  app open at once (each with its own backend), and when the PC is switched off
  halfway:

    * the day is written down only once its backup file is complete;
    * while a backend works on it, it holds a claim. A claim that was never given
      back, because that backend was stopped, ends by itself after an hour.
  """
  use GenServer
  require Logger
  import Ecto.Query
  alias Notepad.{Backup, LocalTime, Repo, Setting}

  @done_key "last_auto_backup_date"
  @claim_key "auto_backup_claim"
  @claim_s 60 * 60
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
  `:already_done`, `:in_progress` (another backend is making it) or
  `{:error, reason}`.
  """
  @spec run(Date.t()) :: {:ok, String.t()} | :already_done | :in_progress | {:error, term()}
  def run(today \\ LocalTime.today()) do
    today = Date.to_iso8601(today)

    with {:claimed, claim} <- claim(today) do
      Backup.delete_leftovers()
      dir = Backup.auto_dir()

      with :ok <- File.mkdir_p(dir),
           {:ok, %{path: path}} <- Backup.create(:system, dir) do
        done(today, claim)
        Backup.prune(dir, Application.fetch_env!(:notepad, :auto_backup_keep))
        {:ok, path}
      else
        error ->
          Logger.error("automatic backup failed: #{inspect(error)}")
          # Let the next hourly check try again.
          give_back(claim)
          {:error, error}
      end
    end
  end

  defp claim(today) do
    now = DateTime.utc_now()

    {:ok, result} =
      Repo.transaction(fn ->
        cond do
          match?(%Setting{value: ^today}, Repo.get(Setting, @done_key)) -> :already_done
          claimed?(Repo.get(Setting, @claim_key), now) -> :in_progress
          true -> {:claimed, put(@claim_key, Ecto.UUID.generate(), now)}
        end
      end)

    result
  end

  # A claim from the future (the clock was set back) does not count either.
  defp claimed?(nil, _now), do: false

  defp claimed?(%Setting{updated_at: since}, now),
    do: DateTime.diff(now, since) in 0..(@claim_s - 1)//1

  defp done(today, claim) do
    {:ok, _} =
      Repo.transaction(fn ->
        put(@done_key, today, DateTime.utc_now())
        give_back(claim)
      end)
  end

  defp give_back(claim) do
    Repo.delete_all(from(s in Setting, where: s.key == @claim_key and s.value == ^claim))
  end

  defp put(key, value, now) do
    (Repo.get(Setting, key) || %Setting{key: key})
    |> Ecto.Changeset.change(value: value, updated_at: now)
    |> Repo.insert_or_update!()

    value
  end
end
