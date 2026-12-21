import Config

# Runs for every environment, including inside the release, before the app starts.

if System.get_env("PHX_SERVER") do
  config :notepad, NotepadWeb.Endpoint, server: true
end

if config_env() == :dev do
  need = fn name ->
    System.get_env(name) ||
      raise "#{name} is missing: copy .env.example to .env and fill it in"
  end

  # Checked here, when the server starts, so mix tasks that don't start it
  # (deps.get, compile) work without them.
  need.("NOTEPAD_REGISTRATION_URL")

  config :notepad, NotepadWeb.Endpoint,
    secret_key_base: need.("SECRET_KEY_BASE"),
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
  # The address built in from .env can be replaced when the app starts, e.g. to
  # try it against a service running on this computer.
  if url = System.get_env("NOTEPAD_REGISTRATION_URL") do
    config :notepad, :registration_url, url
  end

  # The installed app only serves the desktop window. Without a launch token no
  # request is let in at all.
  config :notepad, :desktop_guard, true

  # On Windows and macOS the installer makes one shared folder for every user of
  # the computer: %ProgramData%\OSWORKS Notepad on Windows, /Library/Application
  # Support/OSWORKS Notepad on macOS (see docs/windows-build.md and
  # docs/macos-build.md).
  os =
    case :os.type() do
      {:win32, _} -> :windows
      {:unix, :darwin} -> :macos
      _ -> :linux
    end

  default_data_dir =
    case os do
      :windows -> Path.join(System.get_env("ProgramData", "C:/ProgramData"), "OSWORKS Notepad")
      :macos -> "/Library/Application Support/OSWORKS Notepad"
      :linux -> "/var/lib/osworks-notepad"
    end

  data_dir = System.get_env("NOTEPAD_DATA_DIR", default_data_dir)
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

  # Warnings and errors (a save that failed, and why) go to a small log file
  # of the OS user running the app, so there is something to read when a
  # problem is reported: $XDG_STATE_HOME/osworks-notepad/notepad.log, else
  # ~/.local/state/osworks-notepad/notepad.log. At most 3 files of 1 MB; it never
  # holds the text of a note. On Windows: %LOCALAPPDATA%\OSWORKS Notepad\logs;
  # on macOS: ~/Library/Logs/OSWORKS Notepad.
  log_dir =
    cond do
      dir = System.get_env("NOTEPAD_LOG_DIR") ->
        dir

      os == :macos ->
        Path.join([System.user_home() || System.tmp_dir!(), "Library/Logs", "OSWORKS Notepad"])

      os == :windows ->
        Path.join([
          System.get_env("LOCALAPPDATA") || System.tmp_dir!(),
          "OSWORKS Notepad",
          "logs"
        ])

      true ->
        Path.join(
          System.get_env("XDG_STATE_HOME") ||
            Path.join(System.user_home() || "/tmp", ".local/state"),
          "osworks-notepad"
        )
    end

  if File.mkdir_p(log_dir) == :ok do
    config :notepad, :logger, [
      {:handler, :notepad_file, :logger_std_h,
       %{
         level: :warning,
         config: %{
           file: String.to_charlist(Path.join(log_dir, "notepad.log")),
           max_no_bytes: 1_000_000,
           max_no_files: 3,
           compress_on_rotate: false
         },
         formatter: Logger.Formatter.new(format: "$date $time [$level] $message\n")
       }}
    ]
  end

  # The secret is generated at install time (NFR-09): by the package's postinst
  # on Linux, by the installer's hook (packaging/windows/hooks.nsh) on Windows,
  # by the installer's postinstall script (packaging/macos/scripts) on macOS.
  default_secret_file =
    if os == :linux,
      do: "/etc/osworks-notepad/secret_key_base",
      else: Path.join(data_dir, "secret_key_base")

  secret_file = System.get_env("NOTEPAD_SECRET_FILE", default_secret_file)

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      case File.read(secret_file) do
        {:ok, secret} ->
          String.trim(secret)

        {:error, reason} ->
          raise "cannot read #{secret_file} (#{:file.format_error(reason)}); reinstall Notepad"
      end

  # Port 0 lets the OS pick a free port; the real port is reported to the window.
  port = String.to_integer(System.get_env("PORT", "0"))

  config :notepad, NotepadWeb.Endpoint,
    url: [host: "127.0.0.1", port: port, scheme: "http"],
    http: [ip: {127, 0, 0, 1}, port: port],
    check_origin: {NotepadWeb.DesktopGuard, :valid_origin?, []},
    secret_key_base: secret_key_base
end
