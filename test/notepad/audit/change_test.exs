defmodule Notepad.Audit.ChangeTest do
  use ExUnit.Case, async: true

  alias Notepad.Audit.Change

  doctest Change

  # Works out the text before the change, as someone reading the log would.
  defp undo(new, %{"at" => at, "old" => old_part, "new" => new_part}) do
    chars = String.to_charlist(new)
    {before, rest} = Enum.split(chars, at)
    {^new_part, rest} = rest |> Enum.split(length(String.to_charlist(new_part))) |> to_text()
    to_string(before) <> old_part <> rest
  end

  defp to_text({a, b}), do: {to_string(a), to_string(b)}

  test "short values, numbers and missing values are kept whole" do
    assert Change.details("a", "b") == %{"old" => "a", "new" => "b"}
    assert Change.details(nil, 500) == %{"old" => nil, "new" => 500}
    assert Change.details(nil, "text") == %{"old" => nil, "new" => "text"}
  end

  test "a small change in a long text is a small entry, and can be undone" do
    text = String.duplicate("வாடகை செலுத்தப்பட்டது. Rent paid 🙂. ", 500)
    middle = div(String.length(text), 2)
    {first, last} = String.split_at(text, middle)

    for new <- [
          first <> "typed" <> last,
          first <> String.slice(last, 5..-1//1),
          first <> "மு" <> String.slice(last, 1..-1//1),
          "x" <> text,
          text <> "x",
          first,
          last
        ] do
      details = Change.details(text, new)
      assert String.valid?(details["old"]) and String.valid?(details["new"])
      assert undo(new, details) == text
    end

    small = Change.details(text, first <> "typed" <> last)
    assert byte_size(Jason.encode!(small)) < 100
  end

  test "never cuts a character, even when two characters share bytes" do
    long = String.duplicate("a", 3_000)

    # é and è share their first byte; 🙂 and 🙃 the first three; ā and ŏ the last.
    for {old, new} <- [{"é", "è"}, {"🙂", "🙃"}, {"Ł", "Ɓ"}, {"é", "éé"}, {"éé", "é"}] do
      details = Change.details(long <> old <> long, long <> new <> long)
      assert String.valid?(details["old"]) and String.valid?(details["new"])
      assert details["at"] >= 3_000
      assert undo(long <> new <> long, details) == long <> old <> long
    end
  end
end
