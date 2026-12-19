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

    # Set while the password is a temporary one made by the app (a reset, a new
    # user, or the recovery tool). It signs in once before
    # `temporary_password_until`; the user must then choose their own.
    field :must_change_password, :boolean, default: false
    field :temporary_password_until, :utc_datetime_usec

    # The profile, all optional; the user fills it in on the Account page.
    field :first_name, :string
    field :last_name, :string
    field :display_as, :string, default: "username"
    field :bio, :string
    # Set while the user has a photo (`Notepad.Accounts.Photo`); it also busts
    # the browser's cache of the old one.
    field :photo_updated_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @profile_fields ~w(first_name last_name display_as bio)a
  @display_choices ~w(username first full)

  @doc "How a user's name can be shown: `username`, `first` or `full`."
  def display_choices, do: @display_choices

  @doc "The profile fields a user may change themselves."
  def profile_fields, do: @profile_fields

  @doc """
  Changeset for the user's own profile. Every field is optional; values are
  trimmed and a blank one is cleared.
  """
  @spec profile_changeset(t(), map()) :: Ecto.Changeset.t()
  def profile_changeset(user, attrs) do
    user
    |> cast(attrs, @profile_fields, empty_values: [])
    |> trim_fields(@profile_fields -- [:display_as, :bio])
    |> update_change(:bio, &blank_to_nil(&1 && String.trim_trailing(&1)))
    |> update_change(:display_as, &(blank_to_nil(&1) || "username"))
    |> validate_inclusion(:display_as, @display_choices, message: "choose one of the options")
    |> validate_length(:first_name, max: 60)
    |> validate_length(:last_name, max: 60)
    |> validate_length(:bio, max: 500)
    |> validate_name_shown()
  end

  defp trim_fields(changeset, fields) do
    Enum.reduce(fields, changeset, fn field, cs ->
      update_change(cs, field, &blank_to_nil(&1 && String.trim(&1)))
    end)
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(value), do: if(String.trim(value) == "", do: nil, else: value)

  # "First name" needs a first name, so the shown name is never empty.
  defp validate_name_shown(changeset) do
    case get_field(changeset, :display_as) do
      choice when choice in ["first", "full"] ->
        if get_field(changeset, :first_name),
          do: changeset,
          else: add_error(changeset, :first_name, "is needed to show your name this way")

      _ ->
        changeset
    end
  end

  @username_format ~r/^[a-z0-9][a-z0-9._-]{2,31}$/

  @doc "Changeset for creating a user with a password they chose (the first-run setup)."
  @spec create_changeset(t(), map(), keyword()) :: Ecto.Changeset.t()
  def create_changeset(user, attrs, opts \\ []) do
    user
    |> new_user_changeset(attrs)
    |> cast(attrs, [:password])
    |> validate_required([:password])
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

  @doc """
  Changeset that gives a user a temporary password (already checked by
  `Notepad.Accounts.TempPassword`), valid until `until`.
  """
  @spec temporary_password_changeset(t(), String.t(), DateTime.t()) :: Ecto.Changeset.t()
  def temporary_password_changeset(user, temp, until) do
    change(user,
      hashed_password: Bcrypt.hash_pwd_salt(temp),
      must_change_password: true,
      temporary_password_until: until
    )
  end

  @doc """
  Changeset for a new user made by an Admin or the recovery tool: a username and
  a role; the password is a temporary one set with `temporary_password_changeset/3`.
  """
  @spec new_user_changeset(t(), map()) :: Ecto.Changeset.t()
  def new_user_changeset(user, attrs) do
    user
    |> cast(attrs, [:username, :role])
    |> update_change(:username, &normalize_username/1)
    |> validate_required([:username, :role])
    |> validate_format(:username, @username_format,
      message: "use 3 to 32 lowercase letters, digits, dot, dash or underscore"
    )
    |> unsafe_validate_unique(:username, Notepad.Repo)
    |> unique_constraint(:username)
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
