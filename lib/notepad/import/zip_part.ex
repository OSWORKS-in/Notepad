defmodule Notepad.Import.Zip do
  @moduledoc false
  # Reads parts of a Word or Excel file (a zip) with hard limits. Each part
  # is inflated here in steps, so a part that claims to be small but
  # unpacks to gigabytes is stopped at the limit instead of filling memory.

  @max_part 20_000_000
  @max_total 60_000_000
  @max_entries 4_000

  @type t :: %{bin: binary(), entries: %{String.t() => {non_neg_integer(), non_neg_integer()}}}

  @doc "Opens a zip held in memory."
  @spec open(binary()) :: {:ok, t()} | {:error, :bad_zip}
  def open(bin) do
    with {:ok, [_comment | files]} <- safe_list(bin),
         true <- length(files) <= @max_entries,
         entries =
           for(
             {:zip_file, name, info, _, offset, comp} <- files,
             do: entry(name, info, offset, comp)
           ),
         true <- Enum.sum(for {_, {_, _, size}} <- entries, do: size) <= @max_total do
      {:ok, %{bin: bin, entries: Map.new(entries, fn {name, {o, c, _}} -> {name, {o, c}} end)}}
    else
      _ -> {:error, :bad_zip}
    end
  end

  defp safe_list(bin) do
    :zip.list_dir(bin)
  rescue
    _ -> :error
  end

  defp entry(name, info, offset, comp),
    do: {List.to_string(name), {offset, comp, elem(info, 1)}}

  @doc "The names of the parts."
  @spec names(t()) :: [String.t()]
  def names(zip), do: Map.keys(zip.entries)

  @doc "Whether the zip has a part."
  @spec has?(t(), String.t()) :: boolean()
  def has?(zip, name), do: Map.has_key?(zip.entries, name)

  @doc "One part's bytes, or an error when it is missing, broken or too big."
  @spec read(t(), String.t()) :: {:ok, binary()} | {:error, atom()}
  def read(zip, name) do
    case Map.fetch(zip.entries, name) do
      {:ok, {offset, comp}} -> extract(zip.bin, offset, comp)
      :error -> {:error, :missing}
    end
  end

  defp extract(bin, offset, comp) do
    with <<_::binary-size(offset), "PK", 3, 4, _ver::16, _flags::16, method::little-16,
           _::binary-size(16), name_len::little-16, extra_len::little-16, rest::binary>> <- bin,
         <<_::binary-size(name_len + extra_len), data::binary-size(comp), _::binary>> <- rest do
      case method do
        0 when comp <= @max_part -> {:ok, data}
        8 -> inflate(data)
        _ -> {:error, :bad_zip}
      end
    else
      _ -> {:error, :bad_zip}
    end
  end

  defp inflate(data) do
    z = :zlib.open()

    try do
      :ok = :zlib.inflateInit(z, -15)
      inflate(z, :zlib.safeInflate(z, data), [], 0)
    rescue
      _ -> {:error, :bad_zip}
    after
      :zlib.close(z)
    end
  end

  defp inflate(_z, _, _acc, size) when size > @max_part, do: {:error, :too_big}

  defp inflate(z, {:continue, out}, acc, size),
    do: inflate(z, :zlib.safeInflate(z, []), [acc | out], size + IO.iodata_length(out))

  defp inflate(_z, {:finished, out}, acc, size) do
    if size + IO.iodata_length(out) > @max_part,
      do: {:error, :too_big},
      else: {:ok, IO.iodata_to_binary([acc | out])}
  end
end
