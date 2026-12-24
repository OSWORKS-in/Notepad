import Config

# Digested static assets produced by `mix assets.deploy`.
config :notepad, NotepadWeb.Endpoint, cache_static_manifest: "priv/static/cache_manifest.json"

# The desktop edition serves plain HTTP on 127.0.0.1 only (NFR-08), so no force_ssl.
config :logger, level: :info

# Runtime production configuration is in config/runtime.exs.

# The installed app's registration address is fixed when it is built, from
# NOTEPAD_REGISTRATION_URL in .env (or the build's environment), and must be HTTPS.
case System.get_env("NOTEPAD_REGISTRATION_URL") do
  "https://" <> _ ->
    :ok

  # GitHub passes a repository variable that is not set as an empty value.
  missing when missing in [nil, ""] ->
    raise "NOTEPAD_REGISTRATION_URL is missing. Set it in .env (see .env.example) before building, " <>
            "or on GitHub as the repository variable of the same name."

  other ->
    raise "NOTEPAD_REGISTRATION_URL must start with https:// for a build, got: #{other}"
end
