#!/usr/bin/env bash
# Builds dist/OSNOTEPAD_<version>_amd64.deb in a Debian 12 (bookworm) container.
# The file name matches the Windows and macOS installers; the package inside is
# called osnotepad (apt install / remove osnotepad). It replaces the
# packages called osworks-notepad and notepad-poc in earlier versions.
# The package starts on Debian 12 and on Debian 13 / aBCOS (see
# packaging/Dockerfile.build).
#
#   scripts/build-deb.sh
#
# Needs Docker and an internet connection (Debian packages, Hex packages,
# crates, and the Tailwind/esbuild binaries are downloaded). Later builds reuse
# the cached volumes osnotepad-bookworm-build, -cargo and -mix; delete them
# with `docker volume rm` for a fully fresh build. The build afterwards checks
# that no bundled binary needs a newer glibc than Debian 12's.
#
# The registration service's address comes from NOTEPAD_REGISTRATION_URL in .env
# (see .env.example), or from the environment, which wins.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
base=bookworm
image=osnotepad-build:$base
glibc_max=2.36

docker build -t "$image" -f "$root/packaging/Dockerfile.build" "$root/packaging"

mkdir -p "$root/dist"
docker run --rm \
  -v "$root":/src:ro \
  -v "$root/dist":/out \
  -v "osnotepad-$base-build":/build \
  -v "osnotepad-$base-cargo":/opt/cargo/registry \
  -v "osnotepad-$base-mix":/root/.cache \
  -e GLIBC_MAX="$glibc_max" \
  -e NOTEPAD_REGISTRATION_URL \
  "$image" /src/packaging/build-in-container.sh

# Files made in the container belong to root; hand them to the caller.
docker run --rm -v "$root/dist":/out "$image" chown -R "$(id -u):$(id -g)" /out
ls -l "$root/dist"/OSNOTEPAD_*_amd64.deb
