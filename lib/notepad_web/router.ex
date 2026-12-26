defmodule NotepadWeb.Router do
  use NotepadWeb, :router

  import NotepadWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {NotepadWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers, %{"content-security-policy" => NotepadWeb.csp()}
    plug :fetch_current_user
    plug NotepadWeb.Plugs.Theme
  end

  # The window's first request (NFR-08).
  scope "/desktop", NotepadWeb do
    pipe_through [:browser]
    get "/auth", DesktopController, :auth
  end

  scope "/", NotepadWeb do
    pipe_through [:browser, :redirect_if_signed_in]

    get "/setup", SetupController, :new
    post "/setup", SetupController, :create
    get "/login", SessionController, :new
    post "/login", SessionController, :create
    get "/forgot-password", SessionController, :forgot
    # A registered Admin's own way back in (change request C).
    get "/recover", RecoveryController, :new
    post "/recover", RecoveryController, :create
    get "/recover/password", RecoveryController, :edit
    post "/recover/password", RecoveryController, :update
  end

  # Signed in with a temporary password: the only page open until a password is
  # chosen (change request CR-A3, enforced in NotepadWeb.UserAuth).
  scope "/", NotepadWeb do
    pipe_through [:browser, :require_pending_password]
    get "/choose-password", PasswordController, :new
    post "/choose-password", PasswordController, :create
  end

  scope "/", NotepadWeb do
    pipe_through [:browser]
    delete "/logout", SessionController, :delete
  end

  # Readable signed in or out (linked from the sign-in page).
  scope "/", NotepadWeb do
    pipe_through [:browser]
    get "/terms", PageController, :terms
    get "/privacy", PageController, :privacy
  end

  scope "/", NotepadWeb do
    pipe_through [:browser, :require_user]

    get "/notes/:note_id/assets/:id", NoteAssetController, :show
    get "/users/:id/photo", UserPhotoController, :show

    # One live session for every signed-in screen, so moving between Notes,
    # Account and the Admin pages stays on the same connection and the top bar
    # is never redrawn. Each Admin page checks the role itself
    # (`on_mount {NotepadWeb.UserAuth, :admin_only}`).
    live_session :signed_in,
      on_mount: [{NotepadWeb.UserAuth, :require_user}, NotepadWeb.RegistrationReminder],
      layout: false do
      live "/", NotesLive, :index
      live "/notes/new", NotesLive, :new
      live "/notes/:id", NotesLive, :edit
      live "/account", AccountLive, :index
      live "/admin/users", Admin.UsersLive, :index
      live "/admin/activity", Admin.ActivityLive, :index
      live "/admin/backup", Admin.BackupLive, :index
    end
  end
end
