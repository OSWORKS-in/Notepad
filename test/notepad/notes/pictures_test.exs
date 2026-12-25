defmodule Notepad.Notes.PicturesTest do
  @moduledoc "How many pictures a note, and all notes together, can hold."
  use Notepad.DataCase

  alias Notepad.{Notes, Repo}
  alias Notepad.Audit.Entry
  alias Notepad.Notes.{Asset, Note}

  @mb 1024 * 1024
  @file_info %{file: "pics.docx", format: "docx"}

  setup do
    user = user_fixture()
    %{user: user, note: note_fixture(user, title: "Pictures")}
  end

  defp limits(limits) do
    for {key, value} <- limits do
      before = Application.fetch_env!(:notepad, key)
      Application.put_env(:notepad, key, value)
      on_exit(fn -> Application.put_env(:notepad, key, before) end)
    end
  end

  # A picture of exactly `bytes` bytes: only its first bytes are looked at.
  defp picture(bytes \\ 100), do: "GIF89a" <> :binary.copy(<<0>>, bytes - 6)

  defp add(user, note, data \\ picture()),
    do: Notes.add_asset(user, note.id, %{filename: "a.gif", data: data})

  defp content(keys) do
    %{
      "type" => "doc",
      "content" => for(k <- keys, do: %{"type" => "image", "attrs" => %{"src" => "import:#{k}"}})
    }
  end

  defp import_pictures(user, pictures) do
    images =
      for {data, i} <- Enum.with_index(pictures),
          do: %{key: "#{i}", filename: "a.gif", data: data}

    keys = Enum.map(images, & &1.key)
    Notes.import_note(user, %{"title" => "In", "content" => content(keys)}, images, @file_info)
  end

  test "the limits of the installed app" do
    assert Application.fetch_env!(:notepad, :max_note_pictures) == 100
    assert Application.fetch_env!(:notepad, :max_note_pictures_mb) == 100
    assert Application.fetch_env!(:notepad, :max_all_pictures_mb) == 2048
  end

  test "a note holds a number of pictures, and says why it is full", %{user: user, note: note} do
    limits(max_note_pictures: 2)
    assert {:ok, _} = add(user, note)
    assert {:ok, _} = add(user, note)

    assert {:error, message} = add(user, note)
    assert message =~ "at most 2 pictures"
    assert message =~ "Pictures you removed count too"
    assert Repo.aggregate(Asset, :count) == 2

    # Another note has room of its own.
    assert {:ok, _} = add(user, note_fixture(user))
  end

  test "a note holds an amount of pictures", %{user: user, note: note} do
    limits(max_note_pictures_mb: 2)
    assert {:ok, _} = add(user, note, picture(@mb))
    assert {:error, message} = add(user, note, picture(@mb + 1))
    assert message =~ "at most 2 MB of pictures"
    assert {:ok, _} = add(user, note, picture(@mb))
  end

  test "all notes together hold an amount of pictures", %{user: user, note: note} do
    limits(max_all_pictures_mb: 1)
    assert {:ok, _} = add(user, note, picture(@mb - 100))
    other = note_fixture(user)
    assert {:error, message} = add(user, other, picture(101))
    assert message =~ "All notes together can hold at most 1 MB of pictures"

    {:ok, _} = Notes.delete_note(user, note.id)
    assert {:ok, _} = add(user, other, picture(101))
  end

  test "the limit for all notes is said in GB", %{user: user, note: note} do
    # Two pictures of 1 GB: PostgreSQL has no room for 2 GB in one row of this column.
    for _ <- 1..2, do: {:ok, _} = add(user, note)
    Repo.update_all(Asset, set: [byte_size: 1024 * @mb])

    assert {:error, "All notes together can hold at most 2 GB of pictures." <> _} =
             add(user, note_fixture(user))
  end

  test "an import with too many pictures is refused as a whole", %{user: user} do
    limits(max_note_pictures: 2)
    notes = Repo.aggregate(Note, :count)

    assert {:error, "A note can hold at most 2 pictures."} =
             import_pictures(user, [picture(), picture(), picture()])

    assert Repo.aggregate(Note, :count) == notes
    refute Repo.exists?(from e in Entry, where: e.action == "note_import")

    # Files that are not pictures are left out, so they do not count.
    assert {:ok, _} = import_pictures(user, [picture(), "not a picture", picture()])
  end

  test "a duplicate must fit too; the note itself keeps its pictures", %{user: user} do
    {:ok, note} = import_pictures(user, [picture(), picture(), picture()])
    limits(max_note_pictures: 2)

    assert {:error, "A note can hold at most 2 pictures."} = Notes.duplicate_note(user, note.id)
    assert {:ok, [_, _, _]} = Notes.list_assets(user, note.id)
  end
end
