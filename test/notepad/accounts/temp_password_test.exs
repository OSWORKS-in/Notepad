defmodule Notepad.Accounts.TempPasswordTest do
  use ExUnit.Case, async: true

  alias Notepad.Accounts.{TempPassword, User}

  test "looks like WORD-1234-WORD, with no 0 or 1 (CR-A1)" do
    for _ <- 1..200 do
      temp = TempPassword.generate()
      assert temp =~ TempPassword.format()
      refute temp =~ ~r/[01]/
    end
  end

  test "is not the same twice in a row" do
    temps = for _ <- 1..50, do: TempPassword.generate()
    assert length(Enum.uniq(temps)) == 50
  end

  test "meets the usual password rules" do
    temp = TempPassword.generate()
    assert User.password_changeset(%User{}, %{"password" => temp}, hash: false).valid?
  end
end
