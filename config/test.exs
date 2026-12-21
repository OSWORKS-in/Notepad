import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
case System.get_env("NOTEPAD_DB", "sqlite") do
  "sqlite" ->
    config :notepad, Notepad.Repo,
      database:
        Path.expand("../tmp/test/notepad_test#{System.get_env("MIX_TEST_PARTITION")}.db", __DIR__),
      pool_size: 5,
      journal_mode: :wal,
      synchronous: :full,
      busy_timeout: 5_000,
      default_transaction_mode: :immediate,
      pool: Ecto.Adapters.SQL.Sandbox

  "postgres" ->
    config :notepad, Notepad.Repo,
      url:
        System.get_env("DATABASE_URL", "ecto://postgres:postgres@localhost:55432/notepad_test") <>
          (System.get_env("MIX_TEST_PARTITION") || ""),
      pool_size: System.schedulers_online() * 2,
      pool: Ecto.Adapters.SQL.Sandbox
end

config :notepad, :data_dir, Path.expand("../tmp/test/data", __DIR__)

config :notepad,
  auto_backup_enabled: false,
  registration_flush_on_start: false,
  edit_sweeper_enabled: false,
  snapshot_isolation: false

# The registration service is never called from tests: Req.Test stands in.
config :notepad,
  registration_url: "http://registration.test",
  registration_req_options: [plug: {Req.Test, Notepad.Registration.Client}]

# Fast password hashing in tests only.
config :bcrypt_elixir, :log_rounds, 4

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :notepad, NotepadWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "t4Lh/zvZsD6oTJ8sNyH5NY+hG4L5lYAob+3pCx93zETDkwjwJqEb/BmngMol13Jh",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
