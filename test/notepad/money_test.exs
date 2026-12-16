defmodule Notepad.MoneyTest do
  use ExUnit.Case, async: true
  alias Notepad.Money

  doctest Notepad.Money

  test "0.10 + 0.20 is exactly 0.30 (FR-11)" do
    {:ok, a} = Money.parse("0.10")
    {:ok, b} = Money.parse("0.20")
    assert a + b == 30
    assert Money.to_input(a + b) == "0.30"
  end

  test "accepts the ways people type rupees" do
    assert Money.parse("5") == {:ok, 500}
    assert Money.parse("5.5") == {:ok, 550}
    assert Money.parse(" ₹1,00,000.25 ") == {:ok, 10_000_025}
    assert Money.parse("") == {:ok, nil}
  end

  test "refuses what would lose paise or is not a number" do
    for bad <- ["1.234", "abc", "1.2.3", "-5", "1e5", "999999999999"] do
      assert {:error, _} = Money.parse(bad), "expected #{inspect(bad)} to be refused"
    end
  end

  test "formats with Indian digit grouping" do
    assert Money.format(0) == "₹0.00"
    assert Money.format(123_456_789) == "₹12,34,567.89"
  end
end
