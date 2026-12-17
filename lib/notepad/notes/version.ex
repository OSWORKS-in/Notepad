defmodule Notepad.Notes.Version do
  @moduledoc """
  One entry in a note's version history: the note as one user left it after
  one edit session (opening the note, typing, leaving it).

  While the session is open (`closed_at` is nil) autosave keeps updating the
  row. `base` holds the values from before the session, so closing it can log
  what changed, old and new, as one activity entry (FR-12).

  `kind` is `"create"`, `"edit"` or `"restore"`.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "note_versions" do
    belongs_to :note, Notepad.Notes.Note
    belongs_to :user, Notepad.Accounts.User
    field :username, :string, default: ""
    field :title, :string
    field :body, :string, default: ""
    field :amount_paise, :integer
    field :content, :map
    field :base, :map
    field :kind, :string, default: "edit"
    field :closed_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end
end
