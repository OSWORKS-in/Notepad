defmodule Notepad.Repo.Migrations.CreateNotes do
  @moduledoc "Notes (FR-06). Amounts are integer paise (FR-11)."
  use Ecto.Migration

  def up do
    create table(:notes) do
      add :title, :string, size: 200, null: false
      add :body, :text, null: false, default: ""
      add :amount_paise, :bigint
      add :owner_id, references(:users, on_delete: :restrict), null: false
      timestamps(type: :utc_datetime_usec)
    end

    create index(:notes, [:owner_id, :updated_at])
    create index(:notes, [:updated_at])
  end

  def down do
    drop table(:notes)
  end
end
