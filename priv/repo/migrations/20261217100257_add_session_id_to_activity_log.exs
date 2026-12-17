defmodule Notepad.Repo.Migrations.AddSessionIdToActivityLog do
  @moduledoc """
  Each autosave is logged with the note (FR-12). `session_id` names the edit
  session (`note_versions.id`) a save belongs to, so the activity screen can
  show a session as one row. Not a foreign key: the log keeps its entries
  when a session that changed nothing in the end is removed.
  """
  use Ecto.Migration

  def change do
    alter table(:activity_log) do
      add :session_id, :integer
    end

    create index(:activity_log, [:session_id])
  end
end
