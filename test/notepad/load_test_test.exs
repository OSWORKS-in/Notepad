defmodule Notepad.LoadTestTest do
  use Notepad.DataCase, async: true

  import Notepad.Fixtures

  alias Notepad.{LoadTest, Notes}

  test "refuses when there are no users" do
    assert LoadTest.seed(10) == {:error, :no_users}
  end

  test "shares the notes among active users, newest first" do
    admin = admin_fixture()
    user = user_fixture()

    assert LoadTest.seed(1_000) == {:ok, 1_000}

    {:ok, all} = Notes.list_notes(admin)
    assert all.total_count == 1_000
    assert [%{title: first} | _] = all.entries
    assert first =~ ~r/ 1$/

    assert all.total_paise ==
             Repo.one(from n in "notes", select: type(sum(n.amount_paise), :integer))

    {:ok, own} = Notes.list_notes(user)
    assert own.total_count == 500
  end

  test "the same notes on every run" do
    admin_fixture()
    {:ok, _} = LoadTest.seed(50)
    first = Repo.all(from n in "notes", order_by: n.id, select: {n.title, n.amount_paise})

    Repo.delete_all("notes")
    {:ok, _} = LoadTest.seed(50)
    assert Repo.all(from n in "notes", order_by: n.id, select: {n.title, n.amount_paise}) == first
  end
end
