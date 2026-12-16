defmodule Notepad.Repo.Migrations.CreateActivityLog do
  @moduledoc """
  The activity log (FR-13). Rows are only ever inserted. user_id and note_id are
  plain columns, not foreign keys, so a log entry outlives the note it describes.
  """
  use Ecto.Migration

  def up do
    create table(:activity_log) do
      add :user_id, :bigint
      add :username, :string, size: 64, null: false
      add :action, :string, size: 32, null: false
      add :note_id, :bigint
      add :details, :map, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:activity_log, [:inserted_at])
    create index(:activity_log, [:user_id, :inserted_at])
    create index(:activity_log, [:action, :inserted_at])
  end

  def down do
    drop table(:activity_log)
  end
end
