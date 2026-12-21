defmodule Notepad.Export.CsvFile do
  @moduledoc false
  # CSV: one row per note. UTF-8 with a byte-order mark, so spreadsheet
  # programs show the rupee sign and Indian scripts correctly; Windows line
  # ends; a cell that a spreadsheet would run as a formula starts with an
  # apostrophe.

  alias Notepad.{LocalTime, Money}
  alias Notepad.Export.Item

  NimbleCSV.define(Notepad.Export.CSV, separator: ",", escape: "\"", line_separator: "\r\n")

  @header ["Note ID", "Title", "Owner", "Amount (Rs)", "Created", "Updated", "Body"]

  @doc "Writes `items` to `path` and returns how many there were."
  @spec write(String.t(), Enumerable.t()) :: non_neg_integer()
  def write(path, items) do
    File.open!(path, [:write, :binary], fn io ->
      IO.binwrite(io, "\uFEFF")
      IO.binwrite(io, Notepad.Export.CSV.dump_to_iodata([@header]))

      Enum.reduce(items, 0, fn item, count ->
        IO.binwrite(io, Notepad.Export.CSV.dump_to_iodata([row(item)]))
        count + 1
      end)
    end)
  end

  defp row(%Item{} = item) do
    [
      Integer.to_string(item.id),
      safe(item.title),
      safe(item.owner),
      Money.to_input(item.amount_paise),
      LocalTime.format(item.created),
      LocalTime.format(item.updated),
      safe(item.body)
    ]
  end

  # A cell starting with = + - @ can run as a formula in a spreadsheet program;
  # a leading apostrophe makes it plain text.
  defp safe(<<c, _::binary>> = text) when c in ~c"=+-@\t\r", do: "'" <> text
  defp safe(text), do: text || ""
end
