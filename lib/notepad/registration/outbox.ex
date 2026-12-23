defmodule Notepad.Registration.Outbox do
  @moduledoc """
  Emails a recovery key whose email could not be sent (CR-C4), with no one
  having to sign in: it tries when OSNotepad starts, then every 5 minutes while
  OSNotepad is open, until the service has the key.

  Each try first looks in OSNotepad's own database. While no key is waiting, the
  service is not called, so this adds no network use.

  A failed try never stops OSNotepad: it is logged without the key, and the
  next try comes 5 minutes later.
  """

  use GenServer

  require Logger

  alias Notepad.Registration

  @interval :timer.minutes(5)

  @doc """
  Options: `:enabled` (default: the `:registration_outbox_retry` setting, on
  unless turned off), `:interval` in ms, `:first` (`:now` to try at once, or
  `:later` to wait one interval) and `:name`.
  """
  def start_link(opts \\ []) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, if(name, do: [name: name], else: []))
  end

  @impl true
  def init(opts) do
    if Keyword.get(
         opts,
         :enabled,
         Application.get_env(:notepad, :registration_outbox_retry, true)
       ) do
      interval = Keyword.get(opts, :interval, @interval)

      timer =
        case Keyword.get(opts, :first, :now) do
          :now ->
            send(self(), :retry)
            nil

          :later ->
            Process.send_after(self(), :retry, interval)
        end

      {:ok, %{interval: interval, timer: timer}}
    else
      :ignore
    end
  end

  @impl true
  def handle_info(:retry, state) do
    if state.timer, do: Process.cancel_timer(state.timer)
    try_once()
    {:noreply, %{state | timer: Process.send_after(self(), :retry, state.interval)}}
  end

  defp try_once do
    if Registration.outbox?() do
      case Registration.flush_outbox() do
        {:error, reason} ->
          Logger.warning("recovery key email not sent yet, will retry: #{inspect(reason)}")

        _sent_or_nothing ->
          :ok
      end
    end
  rescue
    # Only the kind of error: its message could hold the key from a query.
    error -> Logger.warning("recovery key email retry failed: #{inspect(error.__struct__)}")
  catch
    :exit, _ -> Logger.warning("recovery key email retry failed: the database did not answer")
  end
end
