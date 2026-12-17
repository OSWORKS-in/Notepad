#!/usr/bin/env bash
# Runs inside the trixie build container (see scripts/build-deb.sh).
# /src is the project (read-only), /build a cached work copy, /out the result.
set -euo pipefail

export MIX_ENV=prod NOTEPAD_DB=sqlite

# Work on a clean copy: never the host's _build, deps or Rust target.
rsync -a --delete \
  --exclude /.git --exclude /_build --exclude /deps --exclude /tmp --exclude /dist \
  --exclude /src-tauri/target --exclude /src-tauri/gen --exclude /priv/static/assets \
  --filter 'P /_build' --filter 'P /deps' --filter 'P /src-tauri/target' \
  /src/ /build/
cd /build

# rsync --delete leaves excluded paths alone, so digested assets and the old
# release would pile up in the cached volume and ship in every later .deb.
rm -rf priv/static/assets priv/static/cache_manifest.json src-tauri/target/rel

mix deps.get --only prod
mix assets.setup

cd src-tauri
cargo tauri build --bundles deb

deb=$(ls -t target/release/bundle/deb/*.deb | head -1)
cp "$deb" /out/
echo "built: $(basename "$deb")"
