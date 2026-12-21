defmodule Notepad.Registration.KeyTest do
  @moduledoc "Recovery keys (CR-C1)."
  use ExUnit.Case, async: true

  alias Notepad.Registration.Key

  @format ~r/^[0-9A-HJKMNP-TV-Z]{4}(-[0-9A-HJKMNP-TV-Z]{4}){4}$/

  test "a key is 20 Crockford characters in five groups" do
    for _ <- 1..200, do: assert(Key.generate() =~ @format)
  end

  test "keys do not repeat" do
    keys = for _ <- 1..1000, do: Key.generate()
    assert length(Enum.uniq(keys)) == 1000
  end

  test "every character of the alphabet appears, so all 100 bits are used" do
    seen = for(_ <- 1..300, do: Key.generate()) |> Enum.join() |> String.replace("-", "")
    assert seen |> String.graphemes() |> Enum.uniq() |> length() == 32
  end

  test "typed keys are read forgivingly" do
    key = "RK7Q-M2XD-94PZ-TWEN-8HJ0"
    assert {:ok, "RK7QM2XD94PZTWEN8HJ0"} = Key.normalize(key)
    assert {:ok, "RK7QM2XD94PZTWEN8HJ0"} = Key.normalize(" rk7q m2xd 94pz twen 8hjo ")
    assert Key.normalize("1111-1111-1111-1111-1111") == Key.normalize("iiii-llll-IIII-LLLL-1i1L")
  end

  test "anything that cannot be a key is refused" do
    assert Key.normalize("RK7Q-M2XD-94PZ-TWEN") == :error
    assert Key.normalize("RK7Q-M2XD-94PZ-TWEN-8HJU") == :error
    assert Key.normalize(nil) == :error
  end

  test "matches?/2 checks the typed key against the kept hash only" do
    key = Key.generate()
    hash = Key.hash(key)

    refute hash =~ String.replace(key, "-", "")
    assert String.length(hash) == 64
    assert Key.matches?(String.downcase(key), hash)
    refute Key.matches?(Key.generate(), hash)
    refute Key.matches?("nonsense", hash)
    refute Key.matches?(key, nil)
  end
end
