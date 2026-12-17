defmodule Notepad.Notes.Note do
  @moduledoc "A note (FR-06): title, body, optional amount in paise, and its owner."
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @title_max 200
  @body_max 100_000

  schema "notes" do
    field :title, :string
    field :body, :string, default: ""
    field :amount_paise, :integer
    # Virtual: what the user typed for the amount, before it is parsed.
    field :amount, :string, virtual: true
    belongs_to :owner, Notepad.Accounts.User
    timestamps(type: :utc_datetime_usec)
  end

  @doc """
  Changeset for user input. The owner is never taken from `attrs`: the Notes
  context sets it from the signed-in user, so a forged form cannot change it.
  """
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(note, attrs) do
    # A blank title counts as missing; a blank body or amount is kept as "" so
    # that clearing them is a real change.
    note
    |> cast(attrs, [:title])
    |> update_change(:title, &String.trim/1)
    |> validate_required([:title], message: "please enter a title")
    |> cast(attrs, [:body, :amount], empty_values: [])
    |> validate_length(:title, max: @title_max)
    |> validate_length(:body, max: @body_max, count: :codepoints)
    |> put_amount()
  end

  defp put_amount(changeset) do
    case fetch_change(changeset, :amount) do
      {:ok, typed} ->
        case Notepad.Money.parse(typed) do
          {:ok, paise} -> put_change(changeset, :amount_paise, paise)
          {:error, message} -> add_error(changeset, :amount, message)
        end

      :error ->
        changeset
    end
  end

  @doc "Maximum title length in characters."
  def title_max, do: @title_max

  @doc "Maximum body length in characters."
  def body_max, do: @body_max
end
