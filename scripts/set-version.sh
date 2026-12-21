#!/usr/bin/env bash
# Sets the version of Notepad in every file that holds it, for a new release.
#
#   scripts/set-version.sh 0.2.1
#
# Changes mix.exs, src-tauri/tauri.conf.json, src-tauri/Cargo.toml,
# src-tauri/Cargo.lock and the version badge in README.md. The release workflow
# refuses a tag whose version differs from these files. See docs/releasing.md.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

new="${1:-}"
if ! printf '%s' "$new" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
  echo "Usage: scripts/set-version.sh 1.2.3" >&2
  exit 1
fi

old="$(sed -nE 's/^ *version: "([^"]+)",.*/\1/p' mix.exs | head -n1)"
export V="$new"

# The first match only in each file: the app's own version, not a dependency's.
perl -0pi -e 's/^(\s*version: )"[^"]*"/$1"$ENV{V}"/m' mix.exs
perl -0pi -e 's/^(\s*"version": )"[^"]*"/$1"$ENV{V}"/m' src-tauri/tauri.conf.json
perl -0pi -e 's/^version = "[^"]*"/version = "$ENV{V}"/m' src-tauri/Cargo.toml
perl -0pi -e 's/(name = "osworks-notepad"\nversion = )"[^"]*"/$1"$ENV{V}"/' src-tauri/Cargo.lock
perl -0pi -e 's{badge/version-[0-9.]+-}{badge/version-$ENV{V}-}' README.md

for f in mix.exs src-tauri/tauri.conf.json src-tauri/Cargo.toml src-tauri/Cargo.lock README.md; do
  if ! grep -q "$new" "$f"; then
    echo "Could not set the version in $f" >&2
    exit 1
  fi
done

echo "Version $old → $new in:"
git diff --stat -- mix.exs src-tauri/tauri.conf.json src-tauri/Cargo.toml src-tauri/Cargo.lock README.md
