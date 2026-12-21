defmodule Notepad.Export.Image do
  @moduledoc false
  # The size in pixels of a picture in a note, read from its header, so Word
  # and PDF files show it at its own size (never wider than the page).

  @doc """
  The width and height of a PNG, JPEG, GIF or WebP image.

      iex> Notepad.Export.Image.size(<<"GIF89a", 3::little-16, 2::little-16, 0>>)
      {:ok, {3, 2}}
      iex> Notepad.Export.Image.size("not a picture")
      :error
  """
  @spec size(binary()) :: {:ok, {pos_integer(), pos_integer()}} | :error
  def size(<<0x89, "PNG\r\n", 0x1A, "\n", _len::32, "IHDR", w::32, h::32, _::binary>>),
    do: ok(w, h)

  def size(<<"GIF8", _v, "a", w::little-16, h::little-16, _::binary>>), do: ok(w, h)

  def size(<<"RIFF", _::binary-size(4), "WEBP", chunk::binary>>), do: webp(chunk)

  def size(<<0xFF, 0xD8, rest::binary>>), do: jpeg(rest)

  def size(_), do: :error

  defp webp(
         <<"VP8 ", _::binary-size(4), _::binary-size(6), w::little-16, h::little-16, _::binary>>
       ),
       do: ok(Bitwise.band(w, 0x3FFF), Bitwise.band(h, 0x3FFF))

  defp webp(<<"VP8L", _::binary-size(4), 0x2F, bits::little-32, _::binary>>) do
    ok(Bitwise.band(bits, 0x3FFF) + 1, Bitwise.band(Bitwise.bsr(bits, 14), 0x3FFF) + 1)
  end

  defp webp(
         <<"VP8X", _::binary-size(4), _::binary-size(4), w::little-24, h::little-24, _::binary>>
       ),
       do: ok(w + 1, h + 1)

  defp webp(_), do: :error

  # JPEG: walk the markers to the first start-of-frame (SOF0–SOF15, except
  # DHT, JPG and DAC, which share the range).
  defp jpeg(<<0xFF, 0xFF, rest::binary>>), do: jpeg(<<0xFF, rest::binary>>)

  defp jpeg(<<0xFF, marker, _len::16, _p, h::16, w::16, _::binary>>)
       when marker in 0xC0..0xCF and marker not in [0xC4, 0xC8, 0xCC],
       do: ok(w, h)

  defp jpeg(<<0xFF, marker, rest::binary>>) when marker in 0xD0..0xD9 or marker == 0x01,
    do: jpeg(rest)

  defp jpeg(<<0xFF, _marker, len::16, rest::binary>>) when len >= 2 do
    case rest do
      <<_::binary-size(len - 2), next::binary>> -> jpeg(next)
      _ -> :error
    end
  end

  defp jpeg(_), do: :error

  defp ok(w, h) when w > 0 and h > 0, do: {:ok, {w, h}}
  defp ok(_, _), do: :error
end
