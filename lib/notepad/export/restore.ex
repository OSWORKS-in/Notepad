defmodule Notepad.Export.Restore do
  @moduledoc false
  # The note's own data, carried inside each Word, Excel and PDF export, so
  # importing the file gives the note back as it was: title, amount,
  # formatting and pictures.
  #
  #   Word and Excel: a customXml part, <notepad xmlns="urn:osworks:notepad:note">,
  #   holding the JSON. It also holds a fingerprint of the file's visible
  #   text: when someone edits the file in Word or Excel the fingerprint no
  #   longer matches, and the import reads the edited file instead.
  #
  #   PDF: a file attachment, notepad-note.json.
  #
  # Restore data read back from a file is never trusted: it goes through the
  # same checks as anything typed in the editor.

  alias Notepad.Export.{Item, Xml}
  alias Notepad.Import

  @ns "urn:osworks:notepad:note"
  @rel_type "http://schemas.openxmlformats.org/officeDocument/2006/relationships/customXml"
  @part "customXml/item1.xml"
  @rels %{docx: "word/_rels/document.xml.rels", xlsx: "xl/_rels/workbook.xml.rels"}

  @doc "The name of the attachment inside an exported PDF."
  @spec pdf_name() :: String.t()
  def pdf_name, do: "notepad-note.json"

  @doc "Adds the restore data to the parts of a Word or Excel file."
  @spec attach([{String.t(), iodata()}], :docx | :xlsx, Item.t()) :: [{String.t(), iodata()}]
  def attach(parts, kind, %Item{} = item) do
    parts = Enum.map(parts, fn {name, data} -> {name, IO.iodata_to_binary(data)} end)
    check = parts |> Map.new() |> reader() |> text(kind) |> check()
    rels = @rels[kind]

    xml = [
      ~s(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n),
      ~s(<notepad xmlns="#{@ns}">),
      Xml.escape(json(item, check)),
      "</notepad>"
    ]

    rel = ~s(<Relationship Id="rIdNotepad" Type="#{@rel_type}" Target="../#{@part}"/>)

    Enum.map(parts, fn
      {^rels, data} -> {rels, String.replace(data, "</Relationships>", rel <> "</Relationships>")}
      part -> part
    end) ++ [{@part, xml}]
  end

  defp reader(map), do: &Map.fetch(map, &1)

  defp text(read, :docx), do: Import.Word.text(read)
  defp text(read, :xlsx), do: Import.Excel.text(read)

  @doc "The note's restore data as JSON, with an optional fingerprint."
  @spec json(Item.t(), String.t() | nil) :: String.t()
  def json(%Item{} = item, check \\ nil) do
    images =
      for id <- Item.image_ids(item.doc), asset = item.assets[id], into: %{} do
        {Integer.to_string(id),
         %{"type" => asset.content_type, "data" => Base.encode64(asset.data)}}
      end

    %{
      "notepad" => 1,
      "title" => item.title,
      "amount_paise" => item.amount_paise,
      "content" => item.doc,
      "images" => images
    }
    |> then(&if(check, do: Map.put(&1, "check", check), else: &1))
    |> Jason.encode!()
  end

  @doc "A short fingerprint of a file's visible text, ignoring spacing."
  @spec check(String.t()) :: String.t()
  def check(text) do
    :crypto.hash(:sha256, String.replace(text, ~r/\s+/u, ""))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 32)
  end

  @doc """
  Finds the restore data in a Word or Excel file, given a function that reads
  its parts. Returns the JSON only when the fingerprint still matches the
  file's text.
  """
  @spec find((String.t() -> {:ok, binary()} | term()), [String.t()], :docx | :xlsx) ::
          {:ok, map()} | :none
  def find(read, names, kind) do
    names
    |> Enum.filter(&Regex.match?(~r{\AcustomXml/item\d+\.xml\z}, &1))
    |> Enum.sort()
    |> Enum.find_value(:none, fn name ->
      with {:ok, xml} <- read.(name),
           {:ok, json} <- own_part(xml),
           {:ok, data} <- decode(json),
           true <- data.check == check(text(read, kind)) do
        {:ok, data}
      else
        _ -> nil
      end
    end)
  end

  defp own_part(xml) do
    collect = fn
      {:start, "n:notepad", _}, :outside -> []
      {:start, _, _}, :outside -> throw({:stop, :other})
      {:text, text}, acc when is_list(acc) -> [acc | text]
      _, acc -> acc
    end

    case Import.Xml.parse(xml, collect, :outside) do
      {:ok, acc} when is_list(acc) -> {:ok, IO.iodata_to_binary(acc)}
      _ -> :error
    end
  end

  @doc """
  Reads restore data: `%{title, amount_paise, content, images}`, with each
  picture's `src` turned into `import:<key>` and `images` a list of
  `%{key, data}`. Anything malformed gives `:error`.
  """
  @spec decode(String.t() | map()) :: {:ok, map()} | :error
  def decode(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, data} -> decode(data)
      _ -> :error
    end
  end

  def decode(%{"notepad" => 1, "content" => %{"type" => "doc"} = content} = data) do
    with title when is_binary(title) or is_nil(title) <- data["title"],
         amount when is_nil(amount) or (is_integer(amount) and amount >= 0) <-
           data["amount_paise"],
         {:ok, images} <- images(data["images"] || %{}) do
      {:ok,
       %{
         check: data["check"],
         title: title,
         amount_paise: amount,
         content: srcs(content, Map.new(images, &{&1.key, true})),
         images: images
       }}
    else
      _ -> :error
    end
  end

  def decode(_), do: :error

  defp images(map) when is_map(map) do
    Enum.reduce_while(map, {:ok, []}, fn
      {key, %{"data" => data}}, {:ok, acc} when is_binary(data) ->
        case Base.decode64(data) do
          {:ok, bin} -> {:cont, {:ok, [%{key: key, filename: "picture", data: bin} | acc]}}
          :error -> {:halt, :error}
        end

      _, _ ->
        {:halt, :error}
    end)
  end

  defp images(_), do: :error

  defp srcs(%{"type" => "image", "attrs" => %{"src" => src} = attrs} = node, keys) do
    key = with id when is_integer(id) <- Item.asset_id(src), do: Integer.to_string(id)

    if is_binary(key) and Map.has_key?(keys, key),
      do: %{node | "attrs" => %{attrs | "src" => "import:" <> key}},
      else: node
  end

  defp srcs(%{"content" => list} = node, keys) when is_list(list),
    do: %{node | "content" => Enum.map(list, &srcs(&1, keys))}

  defp srcs(node, _keys), do: node
end
