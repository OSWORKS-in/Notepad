defmodule Notepad.Import.Xml do
  @moduledoc false
  # Reads the XML inside Word and Excel files as a stream of events, with
  # element and attribute names as strings ("w:p", "r:id") whatever prefix
  # the file used. Names never become atoms. A part that declares a DOCTYPE
  # or an entity is refused, so no entity is ever expanded or fetched.

  @prefixes %{
    "http://schemas.openxmlformats.org/wordprocessingml/2006/main" => "w",
    "http://purl.oclc.org/ooxml/wordprocessingml/main" => "w",
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships" => "r",
    "http://purl.oclc.org/ooxml/officeDocument/relationships" => "r",
    "http://schemas.openxmlformats.org/drawingml/2006/main" => "a",
    "http://purl.oclc.org/ooxml/drawingml/main" => "a",
    "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" => "wp",
    "http://purl.oclc.org/ooxml/drawingml/wordprocessingDrawing" => "wp",
    "urn:schemas-microsoft-com:vml" => "v",
    "http://schemas.openxmlformats.org/markup-compatibility/2006" => "mc",
    "http://schemas.openxmlformats.org/spreadsheetml/2006/main" => "x",
    "http://purl.oclc.org/ooxml/spreadsheetml/main" => "x",
    "http://schemas.openxmlformats.org/package/2006/relationships" => "rel",
    "urn:osworks:notepad:note" => "n"
  }

  @type event ::
          {:start, String.t(), %{String.t() => String.t()}}
          | {:text, String.t()}
          | {:end, String.t()}

  @doc """
  Calls `fun.(event, acc)` for each element start, text and element end.
  `fun` may `throw({:stop, acc})` to finish early with `acc`.
  """
  @spec parse(binary(), (event(), acc -> acc), acc) :: {:ok, acc} | {:error, :bad_xml}
        when acc: term()
  def parse(xml, fun, acc) when is_binary(xml) do
    if declares_entities?(xml) do
      {:error, :bad_xml}
    else
      run(xml, fun, acc)
    end
  end

  defp declares_entities?(xml),
    do: :binary.match(xml, ["<!DOCTYPE", "<!ENTITY", "<!doctype"]) != :nomatch

  defp run(xml, fun, acc) do
    handler = fn event, _location, acc -> handle(event, fun, acc) end

    case :xmerl_sax_parser.stream(xml,
           event_fun: handler,
           event_state: acc,
           external_entities: :none
         ) do
      {:ok, acc, _rest} -> {:ok, acc}
      {:stop, _location, acc, _tags, _state} -> {:ok, acc}
      _ -> {:error, :bad_xml}
    end
  catch
    _, _ -> {:error, :bad_xml}
  end

  defp handle({:startElement, uri, local, _qname, attrs}, fun, acc) do
    attrs =
      Map.new(attrs, fn {a_uri, _prefix, a_local, value} ->
        {name(a_uri, a_local), List.to_string(value)}
      end)

    fun.({:start, name(uri, local), attrs}, acc)
  end

  defp handle({:characters, chars}, fun, acc), do: fun.({:text, List.to_string(chars)}, acc)

  # Text that is only spaces, such as Word's <w:t xml:space="preserve"> </w:t>
  # between two words. The callers keep text only inside their text elements,
  # so the spaces between elements are still left out.
  defp handle({:ignorableWhitespace, chars}, fun, acc),
    do: fun.({:text, List.to_string(chars)}, acc)

  defp handle({:endElement, uri, local, _qname}, fun, acc),
    do: fun.({:end, name(uri, local)}, acc)

  defp handle(_event, _fun, acc), do: acc

  defp name([], local), do: List.to_string(local)

  defp name(uri, local) do
    case Map.fetch(@prefixes, List.to_string(uri)) do
      {:ok, prefix} -> prefix <> ":" <> List.to_string(local)
      :error -> "?:" <> List.to_string(local)
    end
  end

  @doc "Reads a relationships part into `%{id => target}`."
  @spec rels(binary() | nil) :: %{String.t() => String.t()}
  def rels(nil), do: %{}

  def rels(xml) do
    collect = fn
      {:start, "rel:Relationship", %{"Id" => id, "Target" => target} = attrs}, acc ->
        if attrs["TargetMode"] == "External", do: acc, else: Map.put(acc, id, target)

      _, acc ->
        acc
    end

    case parse(xml, collect, %{}) do
      {:ok, map} -> map
      _ -> %{}
    end
  end

  @doc "Resolves a relationship target against the folder of the part that points at it."
  @spec resolve(String.t(), String.t()) :: String.t()
  def resolve("/" <> target, _dir), do: target

  def resolve(target, dir) do
    (String.split(dir, "/", trim: true) ++ String.split(target, "/", trim: true))
    |> Enum.reduce([], fn
      "..", [] -> []
      "..", [_ | rest] -> rest
      ".", acc -> acc
      part, acc -> [part | acc]
    end)
    |> Enum.reverse()
    |> Enum.join("/")
  end
end
