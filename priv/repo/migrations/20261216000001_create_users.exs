defmodule Notepad.Repo.Migrations.CreateUsers do
  @moduledoc "Users, their browser sessions and failed sign-in counters (FR-01..FR-05)."
  use Ecto.Migration

  def up do
    create table(:users) do
      add :username, :string, size: 32, null: false
      add :hashed_password, :string, null: false
      add :role, :string, size: 16, null: false
      add :active, :boolean, null: false, default: true
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:users, [:username])

    create table(:user_sessions) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :token_hash, :binary, null: false
      add :last_seen_at, :utc_datetime_usec, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:user_sessions, [:token_hash])
    create index(:user_sessions, [:user_id])

    # Keyed by the username typed, which may not exist, so it is not a foreign key.
    create table(:login_attempts) do
      add :username, :string, size: 64, null: false
      add :failed_count, :integer, null: false, default: 0
      add :locked_until, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, inserted_at: false)
    end

    create unique_index(:login_attempts, [:username])
  end

  def down do
    drop table(:login_attempts)
    drop table(:user_sessions)
    drop table(:users)
  end
end
