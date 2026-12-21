defmodule NotepadWeb.RecoveryHTML do
  @moduledoc false
  use NotepadWeb, :html

  import NotepadWeb.AccountLive.RegistrationPanel, only: [key_box: 1]

  embed_templates "recovery_html/*"
end
