defmodule Notepad.Repo.Migrations.RemoveContactFromUsers do
  use Ecto.Migration

  # The Profile page no longer asks for an email address or a phone number,
  # so the columns added with the profile go, along with anything typed in them.
  # Older backups that still have the columns restore as before: a backup is
  # copied by the schema's own fields.
  def change do
    alter table(:users) do
      remove :email, :string, size: 254
      remove :phone, :string, size: 20
    end
  end
end
