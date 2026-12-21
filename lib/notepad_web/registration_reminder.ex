defmodule NotepadWeb.RegistrationReminder do
  @moduledoc """
  The reminder to register (CR-B5), for Admins of an install that is not
  registered: "Register to recover on your own, any time.", with Register and
  Hide for 30 days. Shown by `NotepadWeb.Layouts.app/1` when
  `@registration_reminder` is true.

  Also assigns `@recovery_verified`: true for the Admin whose recovery key
  works, who gets a tick by their name.

  Runs after `NotepadWeb.UserAuth`'s on_mount, in the signed-in live
  session. Works with no internet: nothing here uses the network (RT-13).
  """
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4]

  alias Notepad.{Authz, Registration}

  def on_mount(:default, _params, _session, socket) do
    user = socket.assigns.current_user
    show? = Authz.admin?(user) and Registration.reminder?(user)

    {:cont,
     socket
     |> assign(:registration_reminder, show?)
     |> assign(:recovery_verified, Registration.key_holder?(user))
     |> attach_hook(:registration_reminder, :handle_event, &hide/3)}
  end

  defp hide("hide_registration_reminder", _params, socket) do
    Registration.hide_reminder(socket.assigns.current_user)
    {:halt, assign(socket, :registration_reminder, false)}
  end

  defp hide(_event, _params, socket), do: {:cont, socket}
end
