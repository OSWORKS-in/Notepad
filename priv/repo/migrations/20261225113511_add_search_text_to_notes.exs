defmodule Notepad.Repo.Migrations.AddSearchTextToNotes do
  @moduledoc """
  The title and text of each note in lower case, for the search (FR-10). Filled
  here in Elixir, because SQLite's own lower() knows only the letters a to z.
  """
  use Ecto.Migration
  import Ecto.Query

  @chunk 50

  def up do
    alter table(:notes) do
      add :search_text, :text, null: false, default: ""
    end

    flush()
    fill(0)
  end

  def down do
    alter table(:notes) do
      remove :search_text
    end
  end

  # A few notes at a time: a note can hold 100,000 characters.
  defp fill(last_id) do
    notes =
      repo().all(
        from(n in "notes",
          where: n.id > ^last_id,
          order_by: n.id,
          limit: @chunk,
          select: {n.id, n.title, n.body}
        )
      )

    for {id, title, body} <- notes do
      text = "#{title}\n#{body}" |> String.normalize(:nfc) |> String.downcase()
      repo().update_all(from(n in "notes", where: n.id == ^id), set: [search_text: text])
    end

    case List.last(notes) do
      nil -> :ok
      {id, _title, _body} -> fill(id)
    end
  end
end
