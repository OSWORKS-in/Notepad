defmodule Notepad.Audit.Change do
  @moduledoc """
  How one changed value is written in the activity log (FR-12).

  A short value is kept whole:

      iex> Notepad.Audit.Change.details("Rent", "Rent (Dec)")
      %{"old" => "Rent", "new" => "Rent (Dec)"}

  The editor saves a moment after typing stops. Keeping a long text whole, twice
  for every save, would make the log many times larger than the notes. So of a
  long text only the part that changed is kept, with `"at"`: the number of
  characters (code points) before it.

      iex> long = String.duplicate("a", 3_000)
      iex> Notepad.Audit.Change.details(long <> "1 May", long <> "2 May")
      %{"at" => 3000, "old" => "1", "new" => "2"}

  Nothing is lost: with the text after a change, the text before it is that text
  with `"new"` at that place put back to `"old"`.
  """

  # Up to this many bytes, old and new together, a value is kept whole.
  @whole_bytes 2_000

  @doc "The `details` of one field that changed from `old` to `new`."
  @spec details(term(), term()) :: map()
  def details(old, new)
      when is_binary(old) and is_binary(new) and byte_size(old) + byte_size(new) > @whole_bytes do
    start = old |> common_prefix(new) |> back_to_character(old, new)
    <<before::binary-size(^start), old_rest::binary>> = old
    <<_::binary-size(^start), new_rest::binary>> = new

    same = :binary.longest_common_suffix([old_rest, new_rest])
    same = forward_to_character(old_rest, same)

    %{
      "at" => before |> String.to_charlist() |> length(),
      "old" => binary_part(old_rest, 0, byte_size(old_rest) - same),
      "new" => binary_part(new_rest, 0, byte_size(new_rest) - same)
    }
  end

  def details(old, new), do: %{"old" => old, "new" => new}

  defp common_prefix(old, new), do: :binary.longest_common_prefix([old, new])

  # Never cut inside a character: its bytes after the first look like 10xxxxxx.
  defp back_to_character(0, _old, _new), do: 0

  defp back_to_character(at, old, new) do
    if inside_character?(old, at) or inside_character?(new, at),
      do: back_to_character(at - 1, old, new),
      else: at
  end

  # `same` bytes at the end are equal; fewer, if they start inside a character.
  defp forward_to_character(_text, 0), do: 0

  defp forward_to_character(text, same) do
    if inside_character?(text, byte_size(text) - same),
      do: forward_to_character(text, same - 1),
      else: same
  end

  defp inside_character?(text, at) when at >= byte_size(text), do: false
  defp inside_character?(text, at), do: Bitwise.band(:binary.at(text, at), 0xC0) == 0x80
end
