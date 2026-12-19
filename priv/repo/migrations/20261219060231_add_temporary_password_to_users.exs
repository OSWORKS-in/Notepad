defmodule Notepad.Repo.Migrations.AddTemporaryPasswordToUsers do
  use Ecto.Migration

  # A password made by the app (a reset, a new user, or the recovery tool) is
  # temporary: it signs in once, within 7 days, and the user must then choose
  # their own (change request CR-A1 to CR-A5).
  def change do
    alter table(:users) do
      add :must_change_password, :boolean, default: false, null: false
      add :temporary_password_until, :utc_datetime_usec
    end
  end
end
