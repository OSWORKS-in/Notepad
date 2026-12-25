defmodule Notepad.Repo.Migrations.AddOsUserToLoginAttempts do
  @moduledoc """
  Failed sign-ins are counted per username and computer login, so one computer
  login cannot lock a name for another. The rows are only counters: they start
  again at zero.
  """
  use Ecto.Migration

  def up do
    execute "DELETE FROM login_attempts"
    drop unique_index(:login_attempts, [:username])

    alter table(:login_attempts) do
      add :os_user, :string, null: false, default: ""
    end

    create unique_index(:login_attempts, [:username, :os_user])
  end

  def down do
    execute "DELETE FROM login_attempts"
    drop unique_index(:login_attempts, [:username, :os_user])

    alter table(:login_attempts) do
      remove :os_user
    end

    create unique_index(:login_attempts, [:username])
  end
end
