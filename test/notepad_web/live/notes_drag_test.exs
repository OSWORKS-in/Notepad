defmodule NotepadWeb.NotesDragTest do
  # What the .NoteDrag hook sends, and what the page then shows.
  use NotepadWeb.ConnCase

  import Phoenix.LiveViewTest
  alias Notepad.{Notes, Repo}
  alias Notepad.Notes.Note

  setup :signed_in_user

  setup %{user: user} do
    %{
      a: note_fixture(user, title: "A"),
      b: note_fixture(user, title: "B"),
      c: note_fixture(user, title: "C")
    }
  end

  defp row_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#notes > .note-row")
    |> LazyHTML.attribute("data-note-id")
    |> Enum.map(&String.to_integer/1)
  end

  defp move(view, note, side, other) do
    view
    |> element("#list-pane")
    |> render_hook("move_note", %{"id" => "#{note.id}", "side" => side, "other" => "#{other.id}"})
  end

  defp duplicate(view, id),
    do: view |> element("#list-pane") |> render_hook("duplicate_note", %{"id" => "#{id}"})

  test "a moved note stays where it was put, also after a reload",
       %{conn: conn, a: a, b: b, c: c} do
    {:ok, view, _html} = live(conn, ~p"/notes/#{b.id}")
    assert has_element?(view, "#list-pane[data-reorder='true']")

    move(view, a, "above", c)
    assert row_ids(view) == [a.id, c.id, b.id]
    assert has_element?(view, "#sort-toggle[data-sort='mine']", "My order")
    # The open note stays open.
    assert_patch(view, ~p"/notes/#{b.id}")
    assert has_element?(view, "#notes-#{b.id}[aria-current='true']")

    move(view, a, "below", b)
    assert row_ids(view) == [c.id, b.id, a.id]

    {:ok, view, _html} = live(conn, ~p"/")
    assert row_ids(view) == [c.id, b.id, a.id]
    assert has_element?(view, "#sort-toggle[data-sort='mine']")
  end

  test "a User and an Admin each keep their own order of the same notes",
       %{conn: conn, a: a, b: b, c: c} do
    {:ok, view, _html} = live(conn, ~p"/")
    {:ok, admin_view, _html} = live(sign_in(build_conn(), admin_fixture()), ~p"/")
    assert row_ids(admin_view) == [c.id, b.id, a.id]

    move(view, a, "above", c)
    assert row_ids(view) == [a.id, c.id, b.id]
    assert row_ids(admin_view) == [c.id, b.id, a.id]
    assert has_element?(admin_view, "#sort-toggle[data-sort='newest']")

    move(admin_view, c, "below", b)
    assert row_ids(admin_view) == [b.id, c.id, a.id]

    {:ok, view, _html} = live(conn, ~p"/")
    assert row_ids(view) == [a.id, c.id, b.id]
  end

  test "the sort button goes through all three orders, and links keep the choice",
       %{conn: conn, user: user, a: a, b: b, c: c} do
    {:ok, _} = Notes.move_note(user, a.id, {:above, b.id}, "newest")
    {:ok, view, _html} = live(conn, ~p"/")
    assert row_ids(view) == [c.id, a.id, b.id]

    view |> element("#sort-toggle") |> render_click()
    assert_patch(view, ~p"/?sort=newest")
    assert row_ids(view) == [c.id, b.id, a.id]
    assert has_element?(view, ~s|#notes-#{b.id}[href="/notes/#{b.id}?sort=newest"]|)

    view |> element("#sort-toggle") |> render_click()
    assert_patch(view, ~p"/?sort=pinned")

    view |> element("#sort-toggle") |> render_click()
    assert_patch(view, ~p"/")
    assert row_ids(view) == [c.id, a.id, b.id]
  end

  test "a save in My order leaves the note in its place",
       %{conn: conn, user: user, a: a, b: b, c: c} do
    {:ok, _} = Notes.move_note(user, b.id, {:below, a.id}, "newest")
    {:ok, view, _html} = live(conn, ~p"/notes/#{b.id}")

    view
    |> element("#rt-#{b.id}")
    |> render_hook("autosave", %{
      "key" => "#{b.id}",
      "title" => "B two",
      "lock_version" => b.lock_version
    })

    assert row_ids(view) == [c.id, a.id, b.id]
    assert has_element?(view, "#notes-#{b.id} .note-row-title", "B two")
  end

  test "while searching nothing can be moved", %{conn: conn, user: user, a: a, c: c} do
    {:ok, view, _html} = live(conn, ~p"/?q=text")
    refute has_element?(view, "#list-pane[data-reorder]")
    move(view, a, "above", c)
    refute Notes.own_order?(user)
  end

  test "a note of someone else is refused", %{conn: conn, user: user, a: a} do
    theirs = note_fixture(user_fixture(), title: "Theirs")
    {:ok, view, _html} = live(conn, ~p"/notes/new")
    move(view, theirs, "above", a)
    duplicate(view, theirs.id)
    refute Notes.own_order?(user)
    assert Repo.aggregate(Note, :count) == 4
    assert has_element?(view, "#rt-new")
  end

  test "a note dropped on an empty new note becomes a labelled duplicate",
       %{conn: conn, user: user, a: a} do
    {:ok, view, _html} = live(conn, ~p"/notes/new")
    refute has_element?(view, "#duplicate-label")

    duplicate(view, a.id)
    assert [copy] = Repo.all(Note) |> Enum.filter(& &1.duplicate_of_id)
    assert copy.duplicate_of_id == a.id and copy.owner_id == user.id
    assert_patch(view, ~p"/notes/#{copy.id}")
    assert has_element?(view, "#duplicate-label", "Duplicate of “A”")
    assert has_element?(view, "#note_title", "A")
    assert has_element?(view, "#rt-content-#{copy.id}", "Some text")
    assert has_element?(view, "#notes-#{copy.id} .note-row-tag", "Duplicate")
    refute has_element?(view, "#notes-#{a.id} .note-row-tag")

    # The label stays through a save and a reload.
    view
    |> element("#rt-#{copy.id}")
    |> render_hook("autosave", %{
      "key" => "#{copy.id}",
      "title" => "A, January",
      "lock_version" => copy.lock_version
    })

    assert has_element?(view, "#duplicate-label", "Duplicate of “A”")
    assert Repo.get!(Note, a.id).title == "A"

    {:ok, view, _html} = live(conn, ~p"/notes/#{copy.id}")
    assert has_element?(view, "#duplicate-label", "Duplicate of “A”")

    {:ok, _} = Notes.delete_note(user, a.id)
    {:ok, view, _html} = live(conn, ~p"/notes/#{copy.id}")
    assert has_element?(view, "#duplicate-label", "Duplicate")
    refute has_element?(view, "#duplicate-label", "Duplicate of")
  end

  test "a note that is saved is never replaced", %{conn: conn, a: a, b: b} do
    {:ok, view, _html} = live(conn, ~p"/notes/#{b.id}")
    duplicate(view, a.id)
    assert Repo.aggregate(Note, :count) == 3
    assert has_element?(view, "#note_title", "B")

    {:ok, view, _html} = live(conn, ~p"/")
    duplicate(view, a.id)
    assert Repo.aggregate(Note, :count) == 3
  end
end
