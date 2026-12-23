defmodule Notepad.Repo.Migrations.AddOsToActivityLog do
  @moduledoc """
  The system of the desktop an entry was written on: "windows", "macos" or
  "linux". Entries from before this column stay as they are (FR-13), without
  one: it was not recorded then.
  """
  use Ecto.Migration

  def change do
    alter table(:activity_log) do
      add :os, :string, size: 16
    end
  end
end
