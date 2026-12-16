defmodule Notepad.Repo.Migrations.CreateSettings do
  @moduledoc "Small key/value table, e.g. the date of the last automatic backup (FR-16)."
  use Ecto.Migration

  def up do
    create table(:settings, primary_key: false) do
      add :key, :string, size: 64, primary_key: true
      add :value, :string, size: 255, null: false
      timestamps(type: :utc_datetime_usec, inserted_at: false)
    end
  end

  def down do
    drop table(:settings)
  end
end
