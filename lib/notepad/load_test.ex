defmodule Notepad.LoadTest do
  @moduledoc """
  Fills the database with test notes for the load test (AT-13, NFR-05: the list
  of 10,000 notes must open in under 2 seconds).

  The app never calls this. Notes are shared out among the active users, so
  create the Admin (and any other users) first. They are written straight to
  the table without activity-log entries, because the test is about reading.

  In development:

      mix run priv/repo/load_test_seed.exs            # 10,000 notes
      COUNT=50000 mix run priv/repo/load_test_seed.exs

  On an installed system, with the app closed:

      sudo -g osnotepad sh -c 'umask 007; cd /; /usr/lib/osnotepad/rel/bin/notepad eval "Notepad.LoadTest.run(10_000)"'

  Running as group `osnotepad` with umask 007 keeps the database files readable
  by the app; running as root would leave them owned by root.
  """

  import Ecto.Query

  alias Notepad.Accounts.User
  alias Notepad.Notes.Note
  alias Notepad.Repo

  @chunk 500
  # Notes are spread over the past year, newest first.
  @year_seconds 365 * 24 * 60 * 60

  @words ~w(invoice rent electricity water groceries fuel salary advance
            repair stationery courier tea snacks transport mobile internet
            insurance tax refund deposit loan interest supplier customer
            meeting reminder order delivery payment receipt)

  @doc """
  Inserts `count` notes, shared among the active users. Returns the number
  inserted, or `{:error, :no_users}` when there is nobody to own them.
  """
  @spec seed(pos_integer()) :: {:ok, pos_integer()} | {:error, :no_users}
  def seed(count) when is_integer(count) and count > 0 do
    owners = Repo.all(from u in User, where: u.active, order_by: u.id, select: u.id)

    if owners == [] do
      {:error, :no_users}
    else
      # A fixed seed gives the same notes on every run, so timings compare.
      :rand.seed(:exsss, {20_261_214, 1, 1})
      now = DateTime.utc_now()
      owners = List.to_tuple(owners)
      step = max(div(@year_seconds, count), 1)

      1..count
      |> Stream.map(&row(&1, now, step, owners))
      |> Stream.chunk_every(@chunk)
      |> Enum.each(&Repo.insert_all(Note, &1))

      {:ok, count}
    end
  end

  @doc """
  Runs `seed/1` from the release with only the database started (see the
  module doc). Prints the result.
  """
  @spec run(pos_integer()) :: :ok
  def run(count) do
    {:ok, result, _apps} = Ecto.Migrator.with_repo(Repo, fn _repo -> seed(count) end)

    case result do
      {:ok, n} -> IO.puts("inserted #{n} notes")
      {:error, :no_users} -> IO.puts("no users yet: open the app and create the Admin first")
    end
  end

  defp row(n, now, step, owners) do
    at = DateTime.add(now, -n * step, :second)
    title = "#{String.capitalize(Enum.random(@words))} #{n}"
    body = body()

    %{
      title: title,
      body: body,
      search_text: Note.search_text(title, body),
      # About two notes in three have an amount, from 1 paisa to ₹99,999.99.
      amount_paise: if(:rand.uniform(3) == 1, do: nil, else: :rand.uniform(9_999_999)),
      owner_id: elem(owners, rem(n, tuple_size(owners))),
      inserted_at: at,
      updated_at: at
    }
  end

  defp body do
    Enum.map_join(1..:rand.uniform(4), "\n\n", fn _ ->
      Enum.map_join(1..(8 + :rand.uniform(40)), " ", fn _ -> Enum.random(@words) end) <> "."
    end)
  end
end
