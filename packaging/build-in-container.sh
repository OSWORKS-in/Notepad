#!/usr/bin/env bash
# Runs inside the bookworm build container (see scripts/build-deb.sh).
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

# Refuse a package that would not start on the oldest supported Debian: no
# bundled ELF file may need a glibc symbol version newer than GLIBC_MAX.
if [ -n "${GLIBC_MAX:-}" ]; then
  check=$(mktemp -d)
  dpkg-deb -x "$deb" "$check"
  bad=0
  while IFS= read -r f; do
    need=$(objdump -T "$f" 2>/dev/null | grep -o 'GLIBC_[0-9.]*' | sed 's/GLIBC_//' | sort -uV | tail -1 || true)
    if [ -n "$need" ] && [ "$(printf '%s\n%s\n' "$need" "$GLIBC_MAX" | sort -V | tail -1)" != "$GLIBC_MAX" ]; then
      echo "needs GLIBC_$need (> $GLIBC_MAX): ${f#"$check"}" >&2
      bad=1
    fi
  done < <(find "$check" -type f -exec sh -c 'file -b "$1" | grep -q "^ELF"' _ {} \; -print)
  rm -rf "$check"
  [ "$bad" = 0 ] || { echo "glibc check failed" >&2; exit 1; }
  echo "glibc check: every binary runs on glibc $GLIBC_MAX"
fi

# Tauri names the file after the package (osworks-notepad_<version>_amd64.deb);
# ship it under the same name as the other installers.
name=$(basename "$deb")
out="OSWORKS-Notepad_${name#osworks-notepad_}"
cp "$deb" "/out/$out"
echo "built: $out"
