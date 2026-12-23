defmodule Notepad.Repo.Migrations.AddPositionToNoteMarks do
  @moduledoc """
  Each user's own order of the notes list: the note with the highest position
  is on top. Empty for a note the user's order does not hold yet.
  """
  use Ecto.Migration

  def change do
    alter table(:note_marks) do
      add :position, :bigint
    end

    create index(:note_marks, [:user_id, :position])
  end
end
