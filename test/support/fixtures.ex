defmodule Notepad.Fixtures do
  @moduledoc "Test data builders."

  alias Notepad.{Notes, Repo}
  alias Notepad.Accounts.User

  def valid_password, do: "correct horse 42"

  def unique_username(prefix \\ "user"), do: "#{prefix}#{System.unique_integer([:positive])}"

  @doc "Inserts a user directly. Pass `role: \"admin\"` for an Admin."
  def user_fixture(attrs \\ %{}) do
    attrs =
      Map.merge(
        %{"username" => unique_username(), "password" => valid_password(), "role" => "user"},
        Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
      )

    %User{} |> User.create_changeset(attrs) |> Repo.insert!()
  end

  def admin_fixture(attrs \\ %{}),
    do:
      user_fixture(
        Map.merge(%{"username" => unique_username("admin"), "role" => "admin"}, Map.new(attrs))
      )

  def note_fixture(owner, attrs \\ %{}) do
    attrs =
      Map.merge(
        %{"title" => "A note", "body" => "Some text"},
        Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
      )

    {:ok, note} = Notes.create_note(owner, attrs)
    note
  end

  @doc "A fresh, empty folder under tmp/test for files a test writes."
  def tmp_folder(name) do
    dir =
      Path.expand("../../tmp/test/files/#{name}-#{System.unique_integer([:positive])}", __DIR__)

    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    dir
  end
end
