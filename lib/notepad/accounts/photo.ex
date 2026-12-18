defmodule Notepad.Accounts.Photo do
  @moduledoc """
  A user's profile photo. The bytes are kept in the database, so a backup
  holds them, in a table of their own, so loading a user never loads them.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "user_photos" do
    belongs_to :user, Notepad.Accounts.User
    field :content_type, :string
    field :byte_size, :integer
    field :data, :binary, redact: true
    timestamps(type: :utc_datetime_usec)
  end
end
