defmodule Notepad.Repo.Migrations.AddDuplicateOfToNotes do
  @moduledoc """
  The note a duplicate was made from. Not a foreign key: the note stays marked
  as a duplicate when the original is deleted, and a backup can be restored in
  any order.
  """
  use Ecto.Migration

  def change do
    alter table(:notes) do
      add :duplicate_of_id, :bigint
    end
  end
end
