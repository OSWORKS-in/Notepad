defmodule Notepad.Audit.Entry do
  @moduledoc """
  One row of the activity log (FR-13). There is no update changeset: entries are
  written once by `Notepad.Audit` and never changed or deleted by the app.
  """
  use Ecto.Schema

  @actions ~w(sign_in sign_in_failed sign_out note_create note_import note_duplicate note_update
              note_delete access_denied user_create user_activate user_deactivate password_reset
              password_set password_change profile_update photo_change backup restore
              export setup admin_recovery registration_completed
              registration_email_changed registration_removed recovery_key_used
              recovery_key_failed recovery_key_sent)

  schema "activity_log" do
    field :user_id, :integer
    field :username, :string
    field :action, :string
    field :note_id, :integer
    # The edit session an autosave belongs to (`Notepad.Notes.Version` id).
    field :session_id, :integer
    # The desktop's system (`Notepad.Desktop.os/0`); nil in entries from
    # before 0.7.0.
    field :os, :string
    field :details, :map, default: %{}
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc "All actions that can appear in the log."
  def actions, do: @actions
end
