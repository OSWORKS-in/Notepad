defmodule Notepad.Registration.Record do
  @moduledoc """
  The install's registration (change request B). There is at most one.

    * `status` is `"pending"` until the first code is verified, then `"verified"`.
    * `pending_email` holds a new address while it waits for its code (CR-B6).
    * `token` is the service's secret for this install (SV-03).
    * `key_hash` is the SHA-256 of the recovery key (CR-C1); the key itself is
      not kept, except in `outbox_key`, encrypted, while its email is owed
      (CR-C4).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "registration" do
    belongs_to :user, Notepad.Accounts.User
    field :status, :string
    field :email, :string
    field :pending_email, :string
    field :business_name, :string
    field :consent_at, :utc_datetime_usec
    field :token, :string, redact: true
    field :key_hash, :string, redact: true
    field :outbox_key, :string, redact: true
    field :registered_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end

  @email_format ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/

  @doc "The Register form: email, an optional business name and consent (CR-B2)."
  @spec form_changeset(map()) :: Ecto.Changeset.t()
  def form_changeset(attrs) do
    {%{}, %{email: :string, business_name: :string, consent: :boolean}}
    |> cast(attrs, [:email, :business_name, :consent])
    |> update_change(:email, &(&1 |> String.trim() |> String.downcase()))
    |> update_change(:business_name, &String.trim/1)
    |> validate_required([:email], message: "enter your email address")
    |> validate_email()
    |> validate_length(:business_name, max: 100, message: "use at most 100 characters")
    |> validate_consent()
  end

  @doc "The Change email form."
  @spec email_changeset(map()) :: Ecto.Changeset.t()
  def email_changeset(attrs) do
    {%{}, %{email: :string}}
    |> cast(attrs, [:email])
    |> update_change(:email, &(&1 |> String.trim() |> String.downcase()))
    |> validate_required([:email], message: "enter the new email address")
    |> validate_email()
  end

  defp validate_consent(changeset) do
    if get_field(changeset, :consent) == true,
      do: changeset,
      else: add_error(changeset, :consent, "agree to the Privacy Policy to register")
  end

  defp validate_email(changeset) do
    changeset
    |> validate_format(:email, @email_format, message: "this doesn't look like an email address")
    |> validate_length(:email, max: 160, message: "is too long")
  end
end
