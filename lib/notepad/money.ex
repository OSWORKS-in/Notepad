defmodule Notepad.Money do
  @moduledoc """
  Rupee amounts held as integer paise (FR-11).

  Floats are never used: `"0.10"` parses to `10` and `"0.20"` to `20`, so adding
  them gives exactly `30`, shown as `0.30`.

  Accepted input: up to 11 rupee digits and up to 2 decimal places, optionally
  with a leading `₹`, spaces and Indian or Western thousands separators
  (`1,23,456.78`, `123,456.78`). Negative amounts are not accepted in this proof
  of concept. The 11-digit limit keeps the sum of very many notes inside a 64-bit
  integer on both databases.
  """

  @max_rupee_digits 11
  @pattern ~r/^(\d{1,#{@max_rupee_digits}})(?:\.(\d{1,2}))?$/

  @doc """
  Parses a user-entered amount into paise.

  Returns `{:ok, nil}` for blank input (the amount is optional).

      iex> Notepad.Money.parse("0.10")
      {:ok, 10}
      iex> Notepad.Money.parse("₹ 1,23,456.5")
      {:ok, 12345650}
      iex> Notepad.Money.parse("")
      {:ok, nil}
      iex> Notepad.Money.parse("1.234")
      {:error, "use at most 2 decimal places, for example 1250.50"}
  """
  @spec parse(String.t() | nil) :: {:ok, non_neg_integer() | nil} | {:error, String.t()}
  def parse(nil), do: {:ok, nil}

  def parse(input) when is_binary(input) do
    cleaned =
      input
      |> String.trim()
      |> String.replace_prefix("₹", "")
      |> String.replace(~r/[\s,]/u, "")

    cond do
      cleaned == "" ->
        {:ok, nil}

      match = Regex.run(@pattern, cleaned) ->
        {:ok, to_paise(match)}

      Regex.match?(~r/^\d+\.\d{3,}$/, cleaned) ->
        {:error, "use at most 2 decimal places, for example 1250.50"}

      Regex.match?(~r/^\d+(\.\d{1,2})?$/, cleaned) ->
        {:error, "is too large"}

      String.starts_with?(cleaned, "-") ->
        {:error, "cannot be negative"}

      true ->
        {:error, "must be a number of rupees, for example 1250.50"}
    end
  end

  defp to_paise([_, rupees]), do: String.to_integer(rupees) * 100

  defp to_paise([_, rupees, paise]) do
    String.to_integer(rupees) * 100 + String.to_integer(String.pad_trailing(paise, 2, "0"))
  end

  @doc """
  Formats paise as a plain decimal string with no grouping, as typed by users
  and written to CSV files.

      iex> Notepad.Money.to_input(12345650)
      "123456.50"
      iex> Notepad.Money.to_input(nil)
      ""
  """
  @spec to_input(integer() | nil) :: String.t()
  def to_input(nil), do: ""

  def to_input(paise) when is_integer(paise) do
    sign = if paise < 0, do: "-", else: ""
    abs = abs(paise)

    "#{sign}#{div(abs, 100)}.#{abs |> rem(100) |> Integer.to_string() |> String.pad_leading(2, "0")}"
  end

  @doc """
  Formats paise for display with the rupee sign and Indian digit grouping.

      iex> Notepad.Money.format(12345678950)
      "₹12,34,56,789.50"
      iex> Notepad.Money.format(30)
      "₹0.30"
      iex> Notepad.Money.format(nil)
      ""
  """
  @spec format(integer() | nil) :: String.t()
  def format(nil), do: ""

  def format(paise) when is_integer(paise) do
    sign = if paise < 0, do: "-", else: ""
    abs = abs(paise)
    rupees = abs |> div(100) |> Integer.to_string() |> group_indian()
    fraction = abs |> rem(100) |> Integer.to_string() |> String.pad_leading(2, "0")
    "#{sign}₹#{rupees}.#{fraction}"
  end

  # 1234567 -> "12,34,567": the last three digits, then groups of two.
  defp group_indian(digits) when byte_size(digits) <= 3, do: digits

  defp group_indian(digits) do
    {head, last3} = String.split_at(digits, -3)

    head_groups =
      head
      |> String.reverse()
      |> String.graphemes()
      |> Enum.chunk_every(2)
      |> Enum.map(&(&1 |> Enum.reverse() |> Enum.join()))
      |> Enum.reverse()

    Enum.join(head_groups ++ [last3], ",")
  end
end
