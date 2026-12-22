defmodule Notepad.Import.Pdf do
  @moduledoc false
  # PDF: read by the PDF tool (`osworks-notepad-pdf --read`). A PDF Notepad
  # exported carries the note itself as an attachment; any other PDF gives
  # only its text, which is split back into paragraphs and lists here.

  require Logger
  alias Notepad.Export.{Pdf, Restore}
  alias Notepad.Import.Doc

  @timeout :timer.minutes(2)

  @doc """
  Reads the PDF at `path`. Returns `{:restore, data}` for a PDF Notepad
  exported, `{:ok, converted}` for any other, or an error.
  """
  @spec convert(String.t(), String.t(), String.t()) ::
          {:restore, map()} | {:ok, map()} | {:error, atom()}
  def convert(path, filename, work) do
    if Pdf.available?() do
      out = Path.join(work, "read.json")

      try do
        with {:ok, result} <- run(path, out) do
          from_result(result, filename)
        end
      after
        File.rm(out)
      end
    else
      {:error, :no_pdf_tool}
    end
  end

  defp run(path, out) do
    task =
      Task.async(fn ->
        System.cmd(Pdf.tool(), ["--read", path, "--out", out], stderr_to_stdout: true)
      end)

    case Task.yield(task, @timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, {_, 0}} ->
        with {:ok, json} <- File.read(out),
             {:ok, %{} = result} <- Jason.decode(json) do
          {:ok, result}
        else
          _ -> {:error, :not_pdf}
        end

      {:ok, {output, _}} ->
        Logger.info("PDF import could not read the file: #{String.slice(output, 0, 500)}")
        {:error, :not_pdf}

      nil ->
        {:error, :too_long}
    end
  end

  defp from_result(%{"encrypted" => true}, _filename), do: {:error, :encrypted}

  defp from_result(%{"note" => note} = result, filename) when is_binary(note) do
    case Restore.decode(note) do
      {:ok, data} -> {:restore, data}
      :error -> from_result(Map.delete(result, "note"), filename)
    end
  end

  defp from_result(%{"pages" => pages}, filename) when is_list(pages) do
    blocks = pages |> Enum.filter(&is_binary/1) |> Enum.flat_map(&page/1)

    if blocks == [] do
      {:error, :no_text}
    else
      {title, blocks} = title(blocks, filename)
      {:ok, %{title: title, amount_paise: nil, blocks: blocks, images: []}}
    end
  end

  defp from_result(_result, _filename), do: {:error, :not_pdf}

  @doc false
  # One page's text as blocks: paragraphs at blank lines, wrapped lines
  # joined, and runs of "•" or "1." lines made lists.
  def page(text) do
    lines =
      text
      |> logical_order()
      |> String.split(~r/\r\n|\n|\r|\f/)
      |> Enum.map(&String.trim_trailing/1)

    wrap = lines |> Enum.map(&String.length/1) |> Enum.max(fn -> 0 end) |> Kernel.*(0.75)

    lines
    |> Enum.chunk_by(&(String.trim(&1) == ""))
    |> Enum.reject(fn [first | _] -> String.trim(first) == "" end)
    |> Enum.flat_map(&block(&1, wrap))
  end

  defp block(lines, wrap) do
    lines
    |> Enum.map(&String.trim_leading/1)
    |> Enum.reduce([], &group_line/2)
    |> Enum.reverse()
    |> Enum.chunk_by(&list_kind/1)
    |> Enum.map(fn
      [{:text, _} | _] = parts -> paragraph(Enum.flat_map(parts, &elem(&1, 1)), wrap)
      [{kind, _} | _] = items -> list(kind, items, wrap)
    end)
  end

  @bullet ~r/\A[•●▪◦‣∙·\-–*]\s+/u
  @number ~r/\A(\d{1,4})[.)]\s+/

  # A list marker starts an item; any other line continues the item or text
  # before it.
  defp group_line(line, acc) do
    case {marker(line), acc} do
      {nil, []} -> [{:text, [line]}]
      {nil, [{kind, lines} | rest]} -> [{kind, lines ++ [line]} | rest]
      {{kind, text}, acc} -> [{kind, [text]} | acc]
    end
  end

  defp list_kind({{:ordered, _}, _}), do: :ordered
  defp list_kind({kind, _}), do: kind

  defp marker(line) do
    cond do
      Regex.match?(@bullet, line) ->
        {:bullet, Regex.replace(@bullet, line, "", global: false)}

      m = Regex.run(@number, line) ->
        {{:ordered, String.to_integer(Enum.at(m, 1))},
         Regex.replace(@number, line, "", global: false)}

      true ->
        nil
    end
  end

  defp list(:bullet, items, wrap),
    do: Doc.list(:bullet, Enum.map(items, fn {_, lines} -> {[paragraph(lines, wrap)], false} end))

  defp list({:ordered, start}, items, wrap),
    do:
      Doc.list(
        :ordered,
        Enum.map(items, fn {_, lines} -> {[paragraph(lines, wrap)], false} end),
        start
      )

  # A line about as long as the page's longest wrapped onto the next one, so
  # the two are joined with a space; a shorter line ended on purpose, so a
  # line break is kept.
  defp paragraph(lines, wrap) do
    lines
    |> Enum.reduce([], fn
      line, [] ->
        [line]

      line, [prev | rest] = acc ->
        if String.length(last_line(prev)) >= wrap,
          do: [prev <> " " <> line | rest],
          else: [line | acc]
    end)
    |> Enum.reverse()
    |> Enum.join("\n")
    |> Doc.lines_para()
  end

  defp last_line(text), do: text |> String.split("\n") |> List.last()

  # Some PDFs give an Indic vowel sign that is drawn before its consonant in
  # the order it is drawn (e.g. Tamil "ை" then "ர"). In Unicode the sign
  # comes after the consonant, and a sign never follows anything but one, so
  # a sign that does not is moved back behind the consonant after it.
  @prefix_signs [
    {"\u0B95-\u0BB9", "\u0BCD", "\u0BC6\u0BC7\u0BC8"},
    {"\u0915-\u0939\u0958-\u095F", "\u094D", "\u093F"},
    {"\u0995-\u09B9\u09DC-\u09DF", "\u09CD", "\u09BF\u09C7\u09C8"},
    {"\u0D15-\u0D3A", "\u0D4D", "\u0D46\u0D47\u0D48"}
  ]

  defp logical_order(text) do
    @prefix_signs
    |> Enum.reduce(text, fn {consonants, virama, signs}, text ->
      Regex.replace(
        ~r/(?<![#{consonants}])([#{signs}])((?:[#{consonants}]#{virama})*[#{consonants}])/u,
        text,
        "\\2\\1"
      )
    end)
    |> :unicode.characters_to_nfc_binary()
  end

  # A short first line on its own is the title, and is not repeated in the
  # note unless it is all the PDF has. Otherwise the file name is the title.
  defp title(
         [%{"type" => "paragraph", "content" => [%{"text" => text}]} | rest] = blocks,
         filename
       ) do
    line = String.trim(text)

    cond do
      line == "" or String.length(line) > 120 -> {Path.rootname(filename), blocks}
      rest == [] -> {line, blocks}
      true -> {line, rest}
    end
  end

  defp title(blocks, filename), do: {Path.rootname(filename), blocks}
end
