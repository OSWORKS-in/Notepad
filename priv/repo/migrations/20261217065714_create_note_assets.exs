defmodule Notepad.Repo.Migrations.CreateNoteAssets do
  @moduledoc "Images in notes, kept in the database so backups include them."
  use Ecto.Migration

  def change do
    create table(:note_assets) do
      add :note_id, references(:notes, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :nilify_all)
      add :filename, :string, size: 255, null: false
      add :content_type, :string, size: 32, null: false
      add :byte_size, :integer, null: false
      add :data, :binary, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create index(:note_assets, [:note_id])
  end
end
