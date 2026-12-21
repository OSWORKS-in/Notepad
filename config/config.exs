# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :notepad,
  ecto_repos: [Notepad.Repo],
  generators: [timestamp_type: :utc_datetime_usec]

# Database selection (NFR-13). The same application code runs on SQLite (desktop
# edition) and PostgreSQL (hosted edition); only this setting changes. It is read
# at compile time, so `NOTEPAD_DB=postgres mix test` recompiles the Repo.
db_kind =
  case System.get_env("NOTEPAD_DB", "sqlite") do
    "sqlite" -> :sqlite
    "postgres" -> :postgres
    other -> raise "NOTEPAD_DB must be \"sqlite\" or \"postgres\", got: #{inspect(other)}"
  end

config :notepad, :db, db_kind

# Security and housekeeping settings (FR-03, FR-04, FR-16).
config :notepad,
  lockout_max_failures: 5,
  lockout_seconds: 300,
  idle_timeout_seconds: 15 * 60,
  auto_backup_keep: 7,
  auto_backup_enabled: true

# Registration and recovery keys (change request B and C). The OSWORKS
# registration service is the app's only network use; a wrong recovery key
# locks the key for 15 minutes after 5 tries (CR-C5).
config :notepad,
  registration_url: "https://test.osworks.in",
  registration_req_options: [],
  recovery_lockout_seconds: 900

# Configure the endpoint
config :notepad, NotepadWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: NotepadWeb.ErrorHTML, json: NotepadWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Notepad.PubSub,
  live_view: [signing_salt: "xxRZanZ3"]

# The desktop guard (NFR-08) is switched on at runtime when a launch token is given.
config :notepad, :desktop_guard, false

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  notepad: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  notepad: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Shown as [FILTERED] in the request and LiveView logs (debug level): passwords
# and tokens (Phoenix's defaults), plus recovery keys and the emailed
# verification codes (RT-08).
config :phoenix, :filter_parameters, ["password", "token", "key", "code"]

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
