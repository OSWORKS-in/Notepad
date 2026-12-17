defmodule Notepad.AdminSummariesTest do
  @moduledoc "The figures on the Users and Backup pages: Admins only, and correct."
  use Notepad.DataCase, async: false

  alias Notepad.{Accounts, Audit, Backup, LocalTime, Notes}

  setup do
    %{admin: admin_fixture(), anu: user_fixture(username: "anu")}
  end

  test "a User is refused every summary", %{anu: anu} do
    assert {:error, :forbidden} = Notes.count_by_owner(anu)
    assert {:error, :forbidden} = Audit.last_sign_ins(anu)
    assert {:error, :forbidden} = Audit.last_entry(anu, "backup")
    assert {:error, :forbidden} = Backup.current_counts(anu)
  end

  test "note counts per owner", %{admin: admin, anu: anu} do
    note_fixture(anu)
    note_fixture(anu)
    note_fixture(admin)

    assert {:ok, counts} = Notes.count_by_owner(admin)
    assert counts[anu.id] == 2
    assert counts[admin.id] == 1
  end

  test "last sign-in per user, and nothing for someone who never signed in", %{
    admin: admin,
    anu: anu
  } do
    assert {:ok, %{}} = Audit.last_sign_ins(admin)
    {:ok, _} = Accounts.authenticate("anu", valid_password())
    {:ok, _} = Accounts.authenticate("anu", valid_password())

    assert {:ok, sign_ins} = Audit.last_sign_ins(admin)
    assert %DateTime{} = at = sign_ins[anu.id]
    assert DateTime.diff(DateTime.utc_now(), at) < 60
    refute Map.has_key?(sign_ins, admin.id)
  end

  test "the last backup and the current row counts", %{admin: admin, anu: anu} do
    assert {:ok, nil} = Audit.last_entry(admin, "backup")
    note_fixture(anu)

    {:ok, _} = Backup.create(admin, tmp_folder("summaries"))

    assert {:ok, entry} = Audit.last_entry(admin, "backup")
    assert entry.username == admin.username
    assert {:ok, %{"notes" => 1, "users" => 2}} = Backup.current_counts(admin)
  end

  test "friendly local times" do
    now = ~N[2026-12-17 15:00:00]
    today = local_to_utc(~N[2026-12-17 09:05:00])
    yesterday = local_to_utc(~N[2026-12-16 21:30:00])
    older = local_to_utc(~N[2026-12-01 08:00:00])

    assert LocalTime.friendly(today, now) == "Today, 09:05"
    assert LocalTime.friendly(yesterday, now) == "Yesterday, 21:30"
    assert LocalTime.friendly(older, now) == "01 Dec 2026, 08:00"
    assert LocalTime.friendly(nil, now) == ""
  end

  defp local_to_utc(naive) do
    [utc | _] = :calendar.local_time_to_universal_time_dst(NaiveDateTime.to_erl(naive))
    utc |> NaiveDateTime.from_erl!() |> DateTime.from_naive!("Etc/UTC")
  end
end
