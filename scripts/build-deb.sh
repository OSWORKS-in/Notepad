#!/usr/bin/env bash
# Builds dist/notepad-poc_<version>_amd64.deb in a Debian 13 (trixie) container.
#
#   scripts/build-deb.sh
#
# Needs Docker and an internet connection (Debian packages, Hex packages,
# crates, and the Tailwind/esbuild binaries are downloaded). Later builds reuse
# the cached volumes notepad-poc-build, notepad-poc-cargo and notepad-poc-mix;
# delete them with `docker volume rm` for a fully fresh build.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
image=notepad-poc-build:trixie

docker build -t "$image" -f "$root/packaging/Dockerfile.build" "$root/packaging"

mkdir -p "$root/dist"
docker run --rm \
  -v "$root":/src:ro \
  -v "$root/dist":/out \
  -v notepad-poc-build:/build \
  -v notepad-poc-cargo:/opt/cargo/registry \
  -v notepad-poc-mix:/root/.cache \
  "$image" /src/packaging/build-in-container.sh

# Files made in the container belong to root; hand them to the caller.
docker run --rm -v "$root/dist":/out "$image" chown -R "$(id -u):$(id -g)" /out
ls -l "$root/dist"/*.deb
