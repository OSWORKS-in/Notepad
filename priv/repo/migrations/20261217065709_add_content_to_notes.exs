defmodule Notepad.Repo.Migrations.AddContentToNotes do
  @moduledoc """
  Rich text for notes. `content` is the formatted document (JSON); `body` stays
  the plain text used by search, the list, the CSV export and the activity log.
  `lock_version` lets two people editing one note notice each other.
  """
  use Ecto.Migration

  def change do
    alter table(:notes) do
      add :content, :map
      add :lock_version, :integer, null: false, default: 1
      add :updated_by_id, references(:users, on_delete: :nilify_all)
    end
  end
end
