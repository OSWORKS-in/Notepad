defmodule Notepad.Notes.Mark do
  @moduledoc """
  One user's own pin and star on a note, and its place in their own order of
  the list. Nobody else sees them.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "note_marks" do
    belongs_to :user, Notepad.Accounts.User
    belongs_to :note, Notepad.Notes.Note
    field :pinned_at, :utc_datetime_usec
    field :starred_at, :utc_datetime_usec
    # The place in the user's own order: the highest is on top.
    field :position, :integer
    timestamps(type: :utc_datetime_usec)
  end
end
