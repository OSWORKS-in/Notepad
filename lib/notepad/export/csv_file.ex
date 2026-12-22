defmodule Notepad.Export.CsvFile do
  @moduledoc false
  # CSV: one note laid out like the note, as the Excel file is. First the
  # details, a label and its value on each row; a blank row; then the
  # content, one row per paragraph, list item or code line in the first
  # column, and a table's rows as rows of cells.
  #
  # UTF-8 with a byte-order mark, so spreadsheet programs show the rupee sign
  # and Indian scripts correctly; Windows line ends; a cell that a
  # spreadsheet would run as a formula starts with an apostrophe.

  alias Notepad.{LocalTime, Money}
  alias Notepad.Export.{Item, Rows}

  NimbleCSV.define(Notepad.Export.CSV, separator: ",", escape: "\"", line_separator: "\r\n")

  @indent "    "

  @doc "The note as a CSV file."
  @spec render(Item.t()) :: iodata()
  def render(%Item{} = item) do
    details =
      for {label, value} <- Rows.details(item) do
        [label, value(value)]
      end

    content =
      item.doc
      |> Rows.content()
      |> Enum.flat_map(fn
        :blank -> [[""]]
        {:heading, _level, text, _align} -> [[safe(text)]]
        {:text, text, opts} -> [[safe(String.duplicate(@indent, opts.indent) <> text)]]
        {:table, rows} -> for {cells, _header?} <- rows, do: Enum.map(cells, &safe/1)
      end)

    ["\uFEFF", Notepad.Export.CSV.dump_to_iodata(details ++ [[""] | content])]
  end

  defp value({:amount, paise}), do: Money.to_input(paise)
  defp value({:date, nil}), do: ""
  defp value({:date, utc}), do: LocalTime.format(utc)
  defp value(text), do: safe(text || "")

  # A cell starting with = + - @ can run as a formula in a spreadsheet program;
  # a leading apostrophe makes it plain text.
  defp safe(<<c, _::binary>> = text) when c in ~c"=+-@\t\r", do: "'" <> text
  defp safe(text), do: text
end
