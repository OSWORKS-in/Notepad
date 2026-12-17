defmodule Notepad.Notes.Asset do
  @moduledoc """
  An image in a note. The bytes are kept in the database, so a backup holds
  them, and they are served only to people who may open the note.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "note_assets" do
    belongs_to :note, Notepad.Notes.Note
    belongs_to :user, Notepad.Accounts.User
    field :filename, :string
    field :content_type, :string
    field :byte_size, :integer
    field :data, :binary, redact: true
    timestamps(type: :utc_datetime_usec)
  end
end
