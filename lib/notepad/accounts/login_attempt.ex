defmodule Notepad.Accounts.LoginAttempt do
  @moduledoc """
  Failed sign-in counter per typed username and computer login (FR-03). It is kept
  for usernames that do not exist too, so the lockout does not reveal which
  usernames are real.
  """
  use Ecto.Schema

  schema "login_attempts" do
    field :username, :string
    field :os_user, :string, default: ""
    field :failed_count, :integer, default: 0
    field :locked_until, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec, inserted_at: false)
  end
end
