defmodule Notepad.Export.Xml do
  @moduledoc false
  # Text for the XML inside Word and Excel files: escaped, and without the
  # characters XML 1.0 does not allow (most control characters), which would
  # make Word or Excel refuse the whole file.

  @not_allowed ~r/[\x00-\x08\x0B\x0C\x0E-\x1F\x{FFFE}\x{FFFF}]/u

  @doc "Escapes `text` for an XML element or a double-quoted attribute."
  @spec escape(String.t() | nil) :: String.t()
  def escape(nil), do: ""

  def escape(text) when is_binary(text) do
    text
    |> clean()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
  end

  @doc "Removes the characters XML 1.0 does not allow."
  @spec clean(String.t()) :: String.t()
  def clean(text), do: String.replace(text, @not_allowed, "")

  @doc "Packs `{name, data}` parts into a zip, in memory (Word and Excel files are zips)."
  @spec package([{String.t(), iodata()}]) :: binary()
  def package(parts) do
    entries =
      for {name, data} <- parts do
        {String.to_charlist(name), IO.iodata_to_binary(data)}
      end

    {:ok, {_name, zip}} = :zip.create(~c"package.zip", entries, [:memory])
    zip
  end
end
