import Config

# Digested static assets produced by `mix assets.deploy`.
config :notepad, NotepadWeb.Endpoint, cache_static_manifest: "priv/static/cache_manifest.json"

# The desktop edition serves plain HTTP on 127.0.0.1 only (NFR-08), so no force_ssl.
config :logger, level: :info

# Runtime production configuration is in config/runtime.exs.
