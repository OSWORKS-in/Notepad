import Config

# Runs for every environment, including inside the release, before the app starts.

if System.get_env("PHX_SERVER") do
  config :notepad, NotepadWeb.Endpoint, server: true
end

if config_env() == :dev do
  config :notepad, NotepadWeb.Endpoint,
    http: [ip: {127, 0, 0, 1}, port: String.to_integer(System.get_env("PORT", "4000"))],
    live_reload: [
      web_console_logger: true,
      patterns: [
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        ~r"lib/notepad_web/router\.ex$"E,
        ~r"lib/notepad_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

# The desktop window passes a one-time launch token (NFR-08). When present, every
# request must come from the window that was given the token. See NotepadWeb.DesktopGuard.
if token = System.get_env("NOTEPAD_LAUNCH_TOKEN") do
  config :notepad, :desktop_guard, true
  config :notepad, :launch_token, token

  config :notepad, NotepadWeb.Endpoint,
    check_origin: {NotepadWeb.DesktopGuard, :valid_origin?, []}
end

if config_env() == :prod do
  # The installed app only serves the desktop window. Without a launch token no
  # request is let in at all.
  config :notepad, :desktop_guard, true

  data_dir = System.get_env("NOTEPAD_DATA_DIR", "/var/lib/notepad-poc")
  config :notepad, :data_dir, data_dir

  case System.get_env("NOTEPAD_DB", "sqlite") do
    "sqlite" ->
      config :notepad, Notepad.Repo,
        database: Path.join(data_dir, "notepad.db"),
        pool_size: String.to_integer(System.get_env("POOL_SIZE", "5")),
        journal_mode: :wal,
        synchronous: :full,
        busy_timeout: 5_000,
        default_transaction_mode: :immediate

    "postgres" ->
      config :notepad, Notepad.Repo,
        url: System.fetch_env!("DATABASE_URL"),
        pool_size: String.to_integer(System.get_env("POOL_SIZE", "10"))
  end

  # The secret is generated at install time by the package's postinst (NFR-09).
  secret_file = System.get_env("NOTEPAD_SECRET_FILE", "/etc/notepad-poc/secret_key_base")

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      case File.read(secret_file) do
        {:ok, secret} ->
          String.trim(secret)

        {:error, reason} ->
          raise "cannot read #{secret_file} (#{:file.format_error(reason)}); reinstall the package"
      end

  # Port 0 lets the OS pick a free port; the real port is reported to the window.
  port = String.to_integer(System.get_env("PORT", "0"))

  config :notepad, NotepadWeb.Endpoint,
    url: [host: "127.0.0.1", port: port, scheme: "http"],
    http: [ip: {127, 0, 0, 1}, port: port],
    check_origin: {NotepadWeb.DesktopGuard, :valid_origin?, []},
    secret_key_base: secret_key_base
end
