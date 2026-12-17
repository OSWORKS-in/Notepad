defmodule Notepad.LocalTime do
  @moduledoc """
  Converts between UTC (stored in the database) and the PC's local time zone
  (shown on screen, used in backup file names and date filters).

  It uses the operating system's time zone through Erlang's `:calendar`, so no
  time zone database has to be downloaded (NFR-02).
  """

  @doc "UTC `DateTime` to local `NaiveDateTime` (second precision)."
  @spec to_local(DateTime.t()) :: NaiveDateTime.t()
  def to_local(%DateTime{} = utc) do
    utc
    |> DateTime.to_naive()
    |> NaiveDateTime.to_erl()
    |> :calendar.universal_time_to_local_time()
    |> NaiveDateTime.from_erl!()
  end

  @doc "Formats a UTC time for display in local time, e.g. `16 Dec 2026, 14:05`."
  @spec format(DateTime.t() | nil) :: String.t()
  def format(nil), do: ""
  def format(%DateTime{} = utc), do: Calendar.strftime(to_local(utc), "%d %b %Y, %H:%M")

  @doc """
  A short local time for lists: the time today (`14:05`), the day this year
  (`16 Dec`), or the full date before that (`16 Dec 2025`).
  """
  @spec short(DateTime.t() | nil, NaiveDateTime.t()) :: String.t()
  def short(utc, now \\ NaiveDateTime.local_now())
  def short(nil, _now), do: ""

  def short(%DateTime{} = utc, now) do
    local = to_local(utc)

    cond do
      NaiveDateTime.to_date(local) == NaiveDateTime.to_date(now) ->
        Calendar.strftime(local, "%H:%M")

      local.year == now.year ->
        Calendar.strftime(local, "%d %b")

      true ->
        Calendar.strftime(local, "%d %b %Y")
    end
  end

  @doc """
  A local time that reads naturally: `Today, 14:05`, `Yesterday, 09:30`, or the
  full date and time before that.
  """
  @spec friendly(DateTime.t() | nil, NaiveDateTime.t()) :: String.t()
  def friendly(utc, now \\ NaiveDateTime.local_now())
  def friendly(nil, _now), do: ""

  def friendly(%DateTime{} = utc, now) do
    local = to_local(utc)
    today = NaiveDateTime.to_date(now)

    case Date.diff(today, NaiveDateTime.to_date(local)) do
      0 -> Calendar.strftime(local, "Today, %H:%M")
      1 -> Calendar.strftime(local, "Yesterday, %H:%M")
      _ -> format(utc)
    end
  end

  @doc "Local timestamp for file names, e.g. `2026-12-16_140501`."
  @spec file_stamp(DateTime.t()) :: String.t()
  def file_stamp(%DateTime{} = utc \\ DateTime.utc_now()),
    do: Calendar.strftime(to_local(utc), "%Y-%m-%d_%H%M%S")

  @doc "Today's date in local time."
  @spec today() :: Date.t()
  def today, do: DateTime.utc_now() |> to_local() |> NaiveDateTime.to_date()

  @doc "The UTC instant at which the given local date starts."
  @spec start_of_local_day(Date.t()) :: DateTime.t()
  def start_of_local_day(%Date{} = date) do
    local = {Date.to_erl(date), {0, 0, 0}}

    # An empty list means midnight was skipped by a daylight-saving change.
    [utc | _] =
      case :calendar.local_time_to_universal_time_dst(local) do
        [] -> :calendar.local_time_to_universal_time_dst({Date.to_erl(date), {1, 0, 0}})
        list -> list
      end

    utc |> NaiveDateTime.from_erl!() |> DateTime.from_naive!("Etc/UTC")
  end
end
