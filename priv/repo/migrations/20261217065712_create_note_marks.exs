defmodule Notepad.Repo.Migrations.CreateNoteMarks do
  @moduledoc "Personal pins and stars: each user's own, not shared."
  use Ecto.Migration

  def change do
    create table(:note_marks) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :note_id, references(:notes, on_delete: :delete_all), null: false
      add :pinned_at, :utc_datetime_usec
      add :starred_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:note_marks, [:user_id, :note_id])
    create index(:note_marks, [:note_id])
  end
end
