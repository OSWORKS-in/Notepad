defmodule Notepad.Import.Excel do
  @moduledoc false
  # Reads an Excel file (.xlsx). A sheet laid out by OSNotepad's own export
  # becomes the note it came from; any other sheet becomes a table, with a
  # heading for each sheet when there are several. Numbers are shown as
  # written and dates as dates.

  alias Notepad.Import.{Doc, Layout, Xml}

  @max_rows 10_000
  @max_cols 50
  @date_ids Enum.to_list(14..22) ++
              Enum.to_list(27..36) ++ Enum.to_list(45..47) ++ Enum.to_list(50..58)
  @time_ids [18, 19, 20, 21, 45, 46, 47]

  @type read :: (String.t() -> {:ok, binary()} | term())

  @doc "All the values on the sheets, as shown, for the restore fingerprint."
  @spec text(read()) :: String.t()
  def text(read) do
    case sheets(read) do
      {:ok, sheets} ->
        Enum.map_join(sheets, fn s -> Enum.map_join(s.rows, &Enum.join(&1.cells)) end)

      _ ->
        ""
    end
  end

  @doc "Converts the workbook: `%{title, amount_paise, blocks, images}`."
  @spec convert(read(), String.t()) :: {:ok, map()} | {:error, atom()}
  def convert(read, filename) do
    with {:ok, sheets} <- sheets(read) do
      sheets = Enum.reject(sheets, &(&1.rows == []))
      stem = Path.rootname(filename)

      case sheets do
        [first | rest] ->
          if Layout.notepad?(first.rows) do
            note = Layout.notepad(first.rows)

            others =
              Enum.flat_map(
                rest,
                &[Doc.heading(2, [Doc.text(&1.name, [])]), Layout.table(&1.rows)]
              )

            title = if note.title == "", do: stem, else: note.title

            {:ok,
             %{note | title: title}
             |> Map.update!(:blocks, &(&1 ++ others))
             |> Map.put(:images, [])}
          else
            blocks =
              case sheets do
                [only] ->
                  [Layout.table(only.rows)]

                many ->
                  Enum.flat_map(
                    many,
                    &[Doc.heading(2, [Doc.text(&1.name, [])]), Layout.table(&1.rows)]
                  )
              end

            {:ok, %{title: stem, amount_paise: nil, blocks: blocks, images: []}}
          end

        [] ->
          {:ok, %{title: stem, amount_paise: nil, blocks: [], images: []}}
      end
    end
  end

  defp sheets(read) do
    with {:ok, xml} <- read.("xl/workbook.xml"),
         {:ok, book} <- Xml.parse(xml, &book_event/2, %{sheets: [], date1904: false}) do
      rels = Xml.rels(ok(read.("xl/_rels/workbook.xml.rels")))
      ctx = %{strings: strings(read), styles: styles(read), date1904: book.date1904}

      {sheets, _left} =
        book.sheets
        |> Enum.reverse()
        |> Enum.map_reduce(@max_rows, fn {name, id}, left ->
          with true <- left > 0,
               target when is_binary(target) <- rels[id],
               {:ok, xml} <- read.(Xml.resolve(target, "xl")),
               {:ok, rows} <- sheet(xml, ctx, left) do
            {%{name: name, rows: rows}, left - length(rows)}
          else
            _ -> {%{name: name, rows: []}, left}
          end
        end)

      {:ok, sheets}
    else
      {:error, :bad_xml} -> {:error, :bad_xml}
      _ -> {:error, :not_excel}
    end
  end

  defp book_event({:start, "x:sheet", attrs}, acc) do
    if attrs["state"] in ["hidden", "veryHidden"],
      do: acc,
      else: %{acc | sheets: [{attrs["name"] || "Sheet", attrs["r:id"]} | acc.sheets]}
  end

  defp book_event({:start, "x:workbookPr", attrs}, acc),
    do: %{acc | date1904: attrs["date1904"] in ["1", "true"]}

  defp book_event(_event, acc), do: acc

  defp ok({:ok, value}), do: value
  defp ok(_), do: nil

  defp strings(read) do
    with {:ok, xml} <- read.("xl/sharedStrings.xml"),
         {:ok, %{list: list}} <-
           Xml.parse(xml, &string_event/2, %{list: [], buf: nil, t: false, skip: 0}) do
      list |> Enum.reverse() |> List.to_tuple()
    else
      _ -> {}
    end
  end

  defp string_event({:start, "x:si", _}, acc), do: %{acc | buf: []}
  defp string_event({:start, "x:rPh", _}, acc), do: %{acc | skip: acc.skip + 1}
  defp string_event({:end, "x:rPh"}, acc), do: %{acc | skip: acc.skip - 1}
  defp string_event({:start, "x:t", _}, acc), do: %{acc | t: true}
  defp string_event({:end, "x:t"}, acc), do: %{acc | t: false}

  defp string_event({:text, text}, %{t: true, skip: 0, buf: buf} = acc) when buf != nil,
    do: %{acc | buf: [buf | text]}

  defp string_event({:end, "x:si"}, acc),
    do: %{acc | list: [IO.iodata_to_binary(acc.buf || []) | acc.list], buf: nil}

  defp string_event(_event, acc), do: acc

  # Cell formats: the number format, the font and the alignment of each.
  defp styles(read) do
    empty = %{fmts: %{}, fonts: [], xfs: [], in: nil, font: nil, xf: nil}

    with {:ok, xml} <- read.("xl/styles.xml"),
         {:ok, acc} <- Xml.parse(xml, &style_event/2, empty) do
      %{
        fmts: acc.fmts,
        fonts: List.to_tuple(Enum.reverse(acc.fonts)),
        xfs: List.to_tuple(Enum.reverse(acc.xfs))
      }
    else
      _ -> %{fmts: %{}, fonts: {}, xfs: {}}
    end
  end

  defp style_event({:start, "x:numFmt", a}, acc),
    do: %{acc | fmts: Map.put(acc.fmts, int(a["numFmtId"], -1), a["formatCode"] || "")}

  defp style_event({:start, section, _}, acc) when section in ["x:fonts", "x:cellXfs"],
    do: %{acc | in: section}

  defp style_event({:end, section}, acc) when section in ["x:fonts", "x:cellXfs"],
    do: %{acc | in: nil}

  defp style_event({:start, "x:font", _}, %{in: "x:fonts"} = acc),
    do: %{acc | font: %{bold: false, italic: false, size: 11.0, mono: false}}

  defp style_event({:start, name, a}, %{font: font} = acc) when font != nil do
    font =
      case name do
        "x:b" -> %{font | bold: a["val"] not in ["0", "false"]}
        "x:i" -> %{font | italic: a["val"] not in ["0", "false"]}
        "x:sz" -> %{font | size: float(a["val"], 11.0)}
        "x:name" -> %{font | mono: mono?(a["val"])}
        _ -> font
      end

    %{acc | font: font}
  end

  defp style_event({:end, "x:font"}, %{font: font} = acc) when font != nil,
    do: %{acc | fonts: [font | acc.fonts], font: nil}

  defp style_event({:start, "x:xf", a}, %{in: "x:cellXfs"} = acc) do
    xf = %{
      num: int(a["numFmtId"], 0),
      font: int(a["fontId"], 0),
      border: int(a["borderId"], 0),
      align: nil
    }

    %{acc | xf: xf}
  end

  defp style_event({:start, "x:alignment", a}, %{xf: xf} = acc) when xf != nil do
    align =
      case a["horizontal"] do
        a when a in ["center", "centerContinuous"] -> "center"
        "right" -> "right"
        a when a in ["justify", "distributed"] -> "justify"
        _ -> nil
      end

    %{acc | xf: %{xf | align: align}}
  end

  defp style_event({:end, "x:xf"}, %{xf: xf} = acc) when xf != nil,
    do: %{acc | xfs: [xf | acc.xfs], xf: nil}

  defp style_event(_event, acc), do: acc

  defp mono?(nil), do: false

  defp mono?(name),
    do:
      String.downcase(name) in [
        "consolas",
        "courier new",
        "courier",
        "noto sans mono",
        "lucida console"
      ]

  defp sheet(xml, ctx, left) do
    acc = %{rows: [], row: nil, r: 0, cell: nil, v: nil, t: false, skip: 0, left: left}

    case Xml.parse(xml, &sheet_event(&1, &2, ctx), acc) do
      {:ok, acc} -> {:ok, acc.rows |> Enum.reverse() |> dense(ctx)}
      error -> error
    end
  end

  defp sheet_event({:start, "x:row", a}, acc, _ctx) do
    if acc.left <= 0, do: throw({:stop, acc})
    r = int(a["r"], acc.r + 1)
    %{acc | row: {r, []}, r: r}
  end

  defp sheet_event({:end, "x:row"}, %{row: {r, cells}} = acc, _ctx),
    do: %{acc | rows: [{r, Enum.reverse(cells)} | acc.rows], row: nil, left: acc.left - 1}

  defp sheet_event({:start, "x:c", a}, %{row: {_, cells}} = acc, _ctx) do
    previous =
      case cells do
        [{col, _, _} | _] -> col
        [] -> 0
      end

    col = column(a["r"]) || previous + 1
    %{acc | cell: %{col: col, t: a["t"], s: int(a["s"], 0)}, v: []}
  end

  defp sheet_event({:start, "x:rPh", _}, acc, _ctx), do: %{acc | skip: acc.skip + 1}
  defp sheet_event({:end, "x:rPh"}, acc, _ctx), do: %{acc | skip: acc.skip - 1}

  defp sheet_event({:start, tag, _}, %{cell: cell} = acc, _ctx)
       when cell != nil and tag in ["x:v", "x:t"],
       do: %{acc | t: true}

  defp sheet_event({:end, tag}, acc, _ctx) when tag in ["x:v", "x:t"], do: %{acc | t: false}

  defp sheet_event({:text, text}, %{t: true, skip: 0} = acc, _ctx), do: %{acc | v: [acc.v | text]}

  defp sheet_event({:end, "x:c"}, %{cell: cell, row: {r, cells}} = acc, ctx) when cell != nil do
    if cell.col > @max_cols do
      %{acc | cell: nil}
    else
      value = value(cell, IO.iodata_to_binary(acc.v), ctx)
      %{acc | cell: nil, row: {r, [{cell.col, value, cell.s} | cells]}}
    end
  end

  defp sheet_event(_event, acc, _ctx), do: acc

  defp column(nil), do: nil

  defp column(ref) do
    case Regex.run(~r/\A([A-Z]{1,3})\d*\z/, ref) do
      [_, letters] -> letters |> String.to_charlist() |> Enum.reduce(0, &(&2 * 26 + &1 - ?A + 1))
      _ -> nil
    end
  end

  defp value(%{t: "s"}, v, ctx) do
    case Integer.parse(v) do
      {i, _} when i >= 0 and i < tuple_size(ctx.strings) -> elem(ctx.strings, i)
      _ -> ""
    end
  end

  defp value(%{t: t}, v, _ctx) when t in ["inlineStr", "str", "e", "d"], do: v
  defp value(%{t: "b"}, v, _ctx), do: if(v == "1", do: "TRUE", else: "FALSE")
  defp value(_cell, "", _ctx), do: ""

  defp value(cell, v, ctx) do
    case Float.parse(v) do
      {number, _} -> number(number, xf(ctx, cell.s), ctx)
      :error -> v
    end
  end

  defp xf(ctx, s) when s >= 0 and s < tuple_size(ctx.styles.xfs), do: elem(ctx.styles.xfs, s)
  defp xf(_ctx, _s), do: %{num: 0, font: 0, border: 0, align: nil}

  defp font(ctx, xf) do
    if xf.font < tuple_size(ctx.styles.fonts),
      do: elem(ctx.styles.fonts, xf.font),
      else: %{bold: false, italic: false, size: 11.0, mono: false}
  end

  defp number(number, xf, ctx) do
    code = ctx.styles.fmts[xf.num] || ""

    cond do
      xf.num in @time_ids or time_only?(code) ->
        date(number, ctx, "%H:%M")

      xf.num in @date_ids or date_code?(code) ->
        date(number, ctx, if(has_time?(code, xf.num), do: "%d %b %Y, %H:%M", else: "%d %b %Y"))

      xf.num in [9, 10] or String.contains?(code, "%") ->
        compact(number * 100) <> "%"

      true ->
        compact(number)
    end
  end

  defp bare(code), do: code |> String.replace(~r/"[^"]*"|\\.|\[[^\]]*\]/, "") |> String.downcase()

  defp date_code?(code),
    do: Regex.match?(~r/[dy]|m{3,}|\bm\b|mm[^:]/, bare(code)) and not String.contains?(code, "#")

  defp time_only?(code),
    do: (b = bare(code)) != "" and Regex.match?(~r/h/, b) and not Regex.match?(~r/[dy]/, b)

  defp has_time?(code, id), do: id == 22 or Regex.match?(~r/h/, bare(code))

  defp date(serial, ctx, format) do
    base = if ctx.date1904, do: ~N[1904-01-01 00:00:00], else: ~N[1899-12-30 00:00:00]
    seconds = round(serial * 86_400)

    if seconds < 0 or seconds > 2_958_465 * 86_400 do
      compact(serial)
    else
      base |> NaiveDateTime.add(seconds) |> Calendar.strftime(format)
    end
  end

  defp compact(number) when number == trunc(number) and abs(number) < 1.0e15,
    do: Integer.to_string(trunc(number))

  defp compact(number), do: :erlang.float_to_binary(number, [:short])

  # Sparse cells to rows of the same width, with each row's look.
  defp dense([], _ctx), do: []

  defp dense(rows, ctx) do
    width =
      rows
      |> Enum.flat_map(fn {_, cells} -> Enum.map(cells, &elem(&1, 0)) end)
      |> Enum.max(fn -> 1 end)

    first = rows |> List.first() |> elem(0)

    rows
    |> Enum.reduce({[], first}, fn {r, cells}, {acc, next} ->
      gap = List.duplicate(blank(width), min(max(r - next, 0), 1000))
      {[row(cells, width, ctx) | Enum.reverse(gap) ++ acc], r + 1}
    end)
    |> elem(0)
    |> Enum.reverse()
    |> trim_end()
  end

  defp trim_end(rows) do
    rows
    |> Enum.reverse()
    |> Enum.drop_while(&Enum.all?(&1.cells, fn c -> c == "" end))
    |> Enum.reverse()
  end

  defp blank(width), do: %{cells: List.duplicate("", width), table?: false, bold: [], style: %{}}

  defp row(cells, width, ctx) do
    by_col = Map.new(cells, fn {col, value, s} -> {col, {value, s}} end)
    values = for c <- 1..width, do: by_col |> Map.get(c, {"", 0}) |> elem(0)
    present = for {_col, {_, s}} <- by_col, do: xf(ctx, s)
    filled = for {_col, {v, s}} <- by_col, v != "", do: font(ctx, xf(ctx, s)).bold

    first =
      case Enum.find(Enum.sort(cells), fn {_, v, _} -> v != "" end) do
        {_, _, s} -> s
        nil -> 0
      end

    xf = xf(ctx, first)
    font = font(ctx, xf)

    %{
      cells: values,
      table?:
        length(filled) >= 2 or (length(present) >= 2 and Enum.any?(present, &(&1.border > 0))),
      bold: filled,
      style: %{
        size: font.size,
        bold: font.bold,
        italic: font.italic,
        mono: font.mono,
        align: xf.align
      }
    }
  end

  defp int(nil, default), do: default

  defp int(value, default) do
    case Integer.parse(value) do
      {n, _} -> n
      :error -> default
    end
  end

  defp float(nil, default), do: default

  defp float(value, default) do
    case Float.parse(value) do
      {n, _} -> n
      :error -> default
    end
  end
end
