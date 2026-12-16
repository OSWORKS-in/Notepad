defmodule Notepad.Setting do
  @moduledoc "A small key/value setting kept in the database."
  use Ecto.Schema

  @primary_key {:key, :string, autogenerate: false}
  schema "settings" do
    field :value, :string
    timestamps(type: :utc_datetime_usec, inserted_at: false)
  end
end
