defmodule Notepad.Repo.Migrations.AddProfileToUsers do
  @moduledoc """
  A profile for each user: names, how the name is shown, contact details, a
  short bio and a photo. All of it is optional. The photo is kept in its own
  table, so loading a user never loads the image, and in the database, so a
  backup holds it.
  """
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :first_name, :string, size: 60
      add :last_name, :string, size: 60
      add :display_as, :string, size: 16, null: false, default: "username"
      add :email, :string, size: 254
      add :phone, :string, size: 20
      add :bio, :text
      add :photo_updated_at, :utc_datetime_usec
    end

    create table(:user_photos) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :content_type, :string, size: 32, null: false
      add :byte_size, :integer, null: false
      add :data, :binary, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:user_photos, [:user_id])
  end
end
