defmodule Notepad.Export.Item do
  @moduledoc false
  # One note as the export writers see it: what they print, already loaded.

  alias Notepad.{LocalTime, Money}
  alias Notepad.Notes.Content

  @enforce_keys [:id, :title, :owner, :doc, :body]
  defstruct [:id, :title, :owner, :amount_paise, :created, :updated, :doc, :body, assets: %{}]

  @type t :: %__MODULE__{}

  @image_src ~r{\A/notes/\d+/assets/(\d+)\z}

  @doc "Builds the item for `note`, owned by `owner` (a username), with its pictures."
  @spec new(Notepad.Notes.Note.t(), String.t(), map()) :: t()
  def new(note, owner, assets \\ %{}) do
    doc = note.content || Content.from_text(note.body)

    %__MODULE__{
      id: note.id,
      title: note.title,
      owner: owner,
      amount_paise: note.amount_paise,
      created: note.inserted_at,
      updated: note.updated_at,
      doc: doc,
      body: note.body || Content.derive_body(doc),
      assets: assets
    }
  end

  @doc "The asset IDs of the pictures in a document."
  @spec image_ids(map()) :: [integer()]
  def image_ids(doc), do: doc |> images([]) |> Enum.uniq()

  defp images(%{"type" => "image", "attrs" => %{"src" => src}}, acc) do
    case asset_id(src) do
      nil -> acc
      id -> [id | acc]
    end
  end

  defp images(%{"content" => children}, acc) when is_list(children),
    do: Enum.reduce(children, acc, &images/2)

  defp images(_node, acc), do: acc

  @doc "The asset ID in a picture's `src`, or nil."
  @spec asset_id(term()) :: integer() | nil
  def asset_id(src) when is_binary(src) do
    case Regex.run(@image_src, src) do
      [_, id] -> String.to_integer(id)
      _ -> nil
    end
  end

  def asset_id(_), do: nil

  @doc "The picture an image node shows, if the note still has it."
  @spec asset(t(), map()) :: Notepad.Notes.Asset.t() | nil
  def asset(item, attrs), do: Map.get(item.assets, asset_id(attrs["src"]))

  @doc "The title, or a stand-in when there is none."
  @spec title(t()) :: String.t()
  def title(%{title: title}) when is_binary(title) and title != "", do: title
  def title(_item), do: "Untitled note"

  @doc "The grey line under the title: owner, dates and amount."
  @spec meta(t()) :: String.t()
  def meta(item) do
    [
      "By #{item.owner}",
      "Created #{LocalTime.format(item.created)}",
      "Updated #{LocalTime.format(item.updated)}",
      item.amount_paise && "Amount #{Money.format(item.amount_paise)}"
    ]
    |> Enum.filter(& &1)
    |> Enum.join("  ·  ")
  end
end
