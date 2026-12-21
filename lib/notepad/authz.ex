defmodule Notepad.Authz do
  @moduledoc """
  The single place where permission rules live (FR-07, FR-08).

  Every context function that reads or changes data calls `authorize/3` with the
  signed-in user loaded from the database, so the rules hold even if a request
  is forged: the screens hiding a button is never what protects the data.

  | Action                         | Admin | User                 |
  |--------------------------------|-------|----------------------|
  | `:list_notes`, `:create_note`  | yes   | yes                  |
  | `:view_note`, `:edit_note`, `:delete_note` | yes | only own notes |
  | `:list_all_notes`              | yes   | no (own notes only)  |
  | `:manage_users`                | yes   | no                   |
  | `:view_activity`               | yes   | no                   |
  | `:backup`, `:restore`          | yes   | no                   |
  | `:manage_registration`         | yes   | no                   |
  | `:export_notes`                | all   | own notes            |
  | `:change_own_password`         | yes   | yes                  |
  | `:change_own_profile`          | yes   | yes                  |

  Deactivated users are refused everything.
  """

  alias Notepad.Accounts.User
  alias Notepad.Notes.Note

  @admin_only [
    :list_all_notes,
    :manage_users,
    :view_activity,
    :backup,
    :restore,
    :manage_registration
  ]
  @own_note [:view_note, :edit_note, :delete_note]
  @everyone [
    :list_notes,
    :create_note,
    :export_notes,
    :change_own_password,
    :change_own_profile
  ]

  @doc "Returns true if `actor` may perform `action` on `resource`."
  @spec can?(User.t() | nil, atom(), term()) :: boolean()
  def can?(%User{active: true, role: :admin}, action, _resource)
      when action in @admin_only or action in @own_note or action in @everyone,
      do: true

  def can?(%User{active: true, id: id}, action, %Note{owner_id: id}) when action in @own_note,
    do: true

  def can?(%User{active: true}, action, _resource) when action in @everyone, do: true
  def can?(_actor, _action, _resource), do: false

  @doc "Returns `:ok` or `{:error, :forbidden}`."
  @spec authorize(User.t() | nil, atom(), term()) :: :ok | {:error, :forbidden}
  def authorize(actor, action, resource \\ nil) do
    if can?(actor, action, resource), do: :ok, else: {:error, :forbidden}
  end

  @doc "True for an active Admin."
  @spec admin?(User.t() | nil) :: boolean()
  def admin?(%User{active: true, role: :admin}), do: true
  def admin?(_), do: false
end
