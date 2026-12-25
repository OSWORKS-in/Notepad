defmodule Notepad.Notes.Note do
  @moduledoc """
  A note (FR-06): title, formatted text, optional amount in paise, and its owner.

  `content` is the formatted text (`Notepad.Notes.Content`); `body` is its
  plain text, worked out here from `content` whenever `content` is given, so
  the two never disagree. Notes written before formatting existed have only a
  `body`.

  `search_text` is what the search looks in (FR-10): the title and text in lower
  case, also worked out here. It is never loaded with a note.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @title_max 200
  @body_max 100_000

  schema "notes" do
    field :title, :string
    field :body, :string, default: ""
    field :content, :map
    field :search_text, :string, default: "", load_in_query: false
    field :amount_paise, :integer
    field :lock_version, :integer, default: 1
    # Virtual: what the user typed for the amount, before it is parsed.
    field :amount, :string, virtual: true
    # Virtual: the signed-in user's own pin and star (Notepad.Notes.Mark).
    field :pinned, :boolean, virtual: true, default: false
    field :starred, :boolean, virtual: true, default: false
    # The note this one is a duplicate of. It may be deleted since, so this is
    # not an association.
    field :duplicate_of_id, :integer
    # Virtual: the original's title, when the signed-in user may see it.
    field :duplicate_of_title, :string, virtual: true
    belongs_to :owner, Notepad.Accounts.User
    belongs_to :updated_by, Notepad.Accounts.User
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
    |> update_change(:title, &(&1 && String.trim(&1)))
    |> validate_required([:title], message: "please enter a title")
    |> cast(attrs, [:body, :amount], empty_values: [])
    |> cast_content(attrs)
    |> validate_length(:title, max: @title_max)
    |> validate_length(:body, max: @body_max, count: :codepoints)
    |> put_amount()
    |> put_search_text()
  end

  @doc """
  The title and text as the search compares them. The lower case is made here,
  not by the database: SQLite's `lower()` knows only the letters a to z. The same
  letter can be written with different codes (as in Tamil or with an accent), so
  they are brought to one form too.
  """
  @spec search_text(String.t() | nil, String.t() | nil) :: String.t()
  def search_text(title, body), do: searchable("#{title}\n#{body}")

  @doc "Typed search words, in the form `search_text/2` gives."
  @spec searchable(String.t()) :: String.t()
  def searchable(text), do: text |> String.normalize(:nfc) |> String.downcase()

  defp put_search_text(changeset) do
    if changeset.valid? and (changed?(changeset, :title) or changed?(changeset, :body)) do
      text = search_text(get_field(changeset, :title), get_field(changeset, :body))
      put_change(changeset, :search_text, text)
    else
      changeset
    end
  end

  # The formatted text is checked and cleaned, and the plain text is taken
  # from it; a body sent alongside it is ignored.
  defp cast_content(changeset, attrs) do
    changeset = cast(changeset, attrs, [:content])

    case fetch_change(changeset, :content) do
      {:ok, nil} ->
        changeset

      {:ok, content} ->
        case Notepad.Notes.Content.clean(content, changeset.data.id) do
          {:ok, clean} ->
            changeset
            |> put_change(:content, clean)
            |> put_body(Notepad.Notes.Content.derive_body(clean))

          {:error, message} ->
            # A whole sentence the user can act on (see Content.clean/2).
            add_error(changeset, :content, message)
        end

      :error ->
        # Only plain text was given: it replaces the formatted text.
        if changed?(changeset, :body) and changeset.data.content != nil,
          do: put_change(changeset, :content, nil),
          else: changeset
    end
  end

  defp put_body(changeset, body) do
    if body == changeset.data.body,
      do: delete_change(changeset, :body),
      else: put_change(changeset, :body, body)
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
