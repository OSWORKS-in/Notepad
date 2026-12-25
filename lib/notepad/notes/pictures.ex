defmodule Notepad.Notes.Pictures do
  @moduledoc """
  How many pictures fit: in one note, by number and by size, and in all notes
  together, by size. The limits are settings (`config/config.exs`), so that
  pictures cannot fill the disk or make a backup too large to finish.

  A picture taken out of a note's text stays saved with the note, because older
  versions of the note still show it. It counts until the note is deleted.
  Pictures a note already has are never removed because of a limit.
  """

  import Ecto.Query
  alias Notepad.Notes.Asset

  @mb 1024 * 1024

  @doc """
  Checks that pictures of these sizes, in bytes, fit in the note. Call it in the
  transaction that saves them. The error is a message for the person.
  """
  @spec check_room(module(), pos_integer(), [non_neg_integer()]) :: :ok | {:error, String.t()}
  def check_room(_repo, _note_id, []), do: :ok

  def check_room(repo, note_id, sizes) do
    {count, bytes} =
      repo.one(
        from a in Asset,
          where: a.note_id == ^note_id,
          select: {count(a.id), type(coalesce(sum(a.byte_size), 0), :integer)}
      )

    all = repo.one(from a in Asset, select: type(coalesce(sum(a.byte_size), 0), :integer))
    new = Enum.sum(sizes)

    cond do
      count + length(sizes) > limit(:max_note_pictures) ->
        {:error, "A note can hold at most #{limit(:max_note_pictures)} pictures." <> kept(count)}

      bytes + new > limit(:max_note_pictures_mb) * @mb ->
        {:error,
         "A note can hold at most #{size(:max_note_pictures_mb)} of pictures." <> kept(count)}

      all + new > limit(:max_all_pictures_mb) * @mb ->
        {:error,
         "All notes together can hold at most #{size(:max_all_pictures_mb)} of pictures. " <>
           "Delete notes with pictures that you no longer need."}

      true ->
        :ok
    end
  end

  defp kept(0), do: ""

  defp kept(_),
    do:
      " Pictures you removed count too, because older versions of the note use them. " <>
        "Use a new note for more."

  defp limit(key), do: Application.fetch_env!(:notepad, key)

  defp size(key) do
    case limit(key) do
      mb when rem(mb, 1024) == 0 -> "#{div(mb, 1024)} GB"
      mb -> "#{mb} MB"
    end
  end
end
