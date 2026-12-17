defmodule Notepad.Repo.Migrations.CreateNoteVersions do
  @moduledoc """
  Version history. One row per edit session: what one user changed in one note
  between opening and leaving it. `base` holds the values before the session;
  `closed_at` is empty while the session is still open.
  """
  use Ecto.Migration

  def change do
    create table(:note_versions) do
      add :note_id, references(:notes, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :nilify_all)
      add :username, :string, size: 64, null: false, default: ""
      add :title, :string, size: 200, null: false
      add :body, :text, null: false, default: ""
      add :amount_paise, :bigint
      add :content, :map
      add :base, :map
      add :kind, :string, size: 16, null: false, default: "edit"
      add :closed_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:note_versions, [:note_id, :inserted_at])
    create index(:note_versions, [:closed_at])
  end
end
