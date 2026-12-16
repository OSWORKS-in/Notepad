defmodule Notepad.Accounts.User do
  @moduledoc "A person who can sign in. Role is `:admin` or `:user` (section 3 of the SRS)."
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "users" do
    field :username, :string
    field :password, :string, virtual: true, redact: true
    field :hashed_password, :string, redact: true
    field :role, Ecto.Enum, values: [:admin, :user], default: :user
    field :active, :boolean, default: true
    timestamps(type: :utc_datetime_usec)
  end

  @username_format ~r/^[a-z0-9][a-z0-9._-]{2,31}$/

  @doc "Changeset for creating a user (by the first-run setup or by an Admin)."
  @spec create_changeset(t(), map(), keyword()) :: Ecto.Changeset.t()
  def create_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:username, :password, :role])
    |> update_change(:username, &normalize_username/1)
    |> validate_required([:username, :password, :role])
    |> validate_format(:username, @username_format,
      message: "use 3 to 32 lowercase letters, digits, dot, dash or underscore"
    )
    |> unsafe_validate_unique(:username, Notepad.Repo)
    |> unique_constraint(:username)
    |> validate_password(opts)
  end

  @doc """
  Changeset for setting a new password. Pass `hash: false` for live form
  validation, so bcrypt does not run on every keystroke.
  """
  @spec password_changeset(t(), map(), keyword()) :: Ecto.Changeset.t()
  def password_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:password])
    |> validate_required([:password])
    |> validate_password(opts)
  end

  defp validate_password(changeset, opts) do
    changeset =
      changeset
      |> validate_length(:password, min: 8, message: "must be at least 8 characters")
      |> validate_length(:password, max: 72, count: :bytes, message: "is too long")
      # Checked only when the form sends a confirmation field.
      |> validate_confirmation(:password, message: "the two passwords are not the same")

    if Keyword.get(opts, :hash, true), do: hash_password(changeset), else: changeset
  end

  defp hash_password(changeset) do
    case {changeset.valid?, get_change(changeset, :password)} do
      {true, password} when is_binary(password) ->
        changeset
        |> put_change(:hashed_password, Bcrypt.hash_pwd_salt(password))
        |> delete_change(:password)

      _ ->
        changeset
    end
  end

  @doc "Lower-cases and trims a username, so sign-in is case-insensitive."
  @spec normalize_username(term()) :: String.t()
  def normalize_username(username) when is_binary(username),
    do: username |> String.trim() |> String.downcase()

  def normalize_username(_), do: ""
end
