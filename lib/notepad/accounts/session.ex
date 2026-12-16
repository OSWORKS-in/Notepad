defmodule Notepad.Accounts.Session do
  @moduledoc """
  A signed-in session. The cookie holds a random token; only its SHA-256 hash is
  stored, so a copy of the database does not let anyone take over a session.
  `last_seen_at` drives the 15-minute idle sign-out (FR-04).
  """
  use Ecto.Schema

  schema "user_sessions" do
    belongs_to :user, Notepad.Accounts.User
    field :token_hash, :binary, redact: true
    field :last_seen_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
