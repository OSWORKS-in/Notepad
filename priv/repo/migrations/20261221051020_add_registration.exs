defmodule Notepad.Repo.Migrations.AddRegistration do
  use Ecto.Migration

  # The install's registration with the OSWORKS registration service (change
  # request B and C). At most one row. The recovery key itself is never kept:
  # only its SHA-256, plus the key for as long as its email is still owed
  # because the computer was offline (CR-C4).
  def change do
    create table(:registration) do
      add :user_id, references(:users, on_delete: :nothing), null: false
      add :status, :string, null: false
      add :email, :string, null: false
      add :pending_email, :string
      add :business_name, :string
      add :consent_at, :utc_datetime_usec, null: false
      add :token, :string
      add :key_hash, :string
      add :outbox_key, :string
      add :registered_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end
  end
end
