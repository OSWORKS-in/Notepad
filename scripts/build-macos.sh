#!/usr/bin/env bash
# Builds the macOS installer of OSNotepad: "osnotepad_<version>_<arch>.pkg".
#
# Run on a Mac, from any folder:
#
#     scripts/build-macos.sh              # full build
#     scripts/build-macos.sh --skip-clean # keep the previous assets and release
#
# It checks the tools, builds the Elixir release (signed ad hoc, see mix.exs)
# and the Tauri window into "OSNotepad.app", wraps the app in an installer
# package that also creates the shared data folder (packaging/macos/scripts),
# and puts the package in dist/. It stops at the first step that fails.
#
# The package is built for this Mac's chip: Apple Silicon (aarch64) or Intel
# (x64). Needs: Erlang/OTP 27, Elixir 1.19, Rust, the Tauri CLI v2
# (cargo install tauri-cli --version "^2" --locked) and the Xcode Command Line
# Tools (xcode-select --install). See docs/macos-build.md.
set -euo pipefail

skip_clean=0
for arg in "$@"; do
  case "$arg" in
    --skip-clean) skip_clean=1 ;;
    -h | --help)
      sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "Unknown option: $arg (try --help)" >&2
      exit 2
      ;;
  esac
done

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

step() { printf '\n\033[36m==> %s\033[0m\n' "$1"; }
fail() {
  printf '\n\033[31mERROR: %s\033[0m\n' "$1" >&2
  exit 1
}
run() {
  printf '\033[90m    %s\033[0m\n' "$*"
  "$@" || fail "'$*' failed (exit code $?)."
}
need() { command -v "$1" >/dev/null 2>&1 || fail "'$1' was not found. $2"; }

# --- 1. Tools -----------------------------------------------------------------
step "Checking the build tools"

[ "$(uname -s)" = Darwin ] || fail "This script builds the macOS package and runs on macOS only."

case "$(uname -m)" in
  arm64) arch=aarch64 rust_host=aarch64-apple-darwin ;;
  x86_64) arch=x64 rust_host=x86_64-apple-darwin ;;
  *) fail "Unsupported Mac chip: $(uname -m)." ;;
esac
echo "    macOS $(sw_vers -productVersion), $(uname -m)"

xcode-select -p >/dev/null 2>&1 || fail "The Xcode Command Line Tools are missing. Run: xcode-select --install"
need cc "Run: xcode-select --install"
need make "Run: xcode-select --install"
need codesign "Run: xcode-select --install"
need pkgbuild "pkgbuild is part of macOS; this system is missing it."

need erl "Install Erlang/OTP 27 (for example: brew install erlang@27, or mise/asdf)."
need elixir "Install Elixir 1.19 for OTP 27 (https://elixir-lang.org/install.html#macos)."
need mix "Install Elixir 1.19 for OTP 27 (https://elixir-lang.org/install.html#macos)."
need cargo "Install Rust with rustup (https://rustup.rs)."

version_text=$(elixir --version 2>/dev/null || true)
otp=$(printf '%s\n' "$version_text" | sed -n 's/.*Erlang\/OTP \([0-9][0-9]*\).*/\1/p' | head -1)
[ -n "$otp" ] || fail "Could not read the Erlang/OTP version from 'elixir --version':
$version_text"
[ "$otp" -ge 27 ] || fail "Erlang/OTP 27 or later is needed (found $otp)."
echo "    Erlang/OTP $otp"

elixir_version=$(printf '%s\n' "$version_text" | sed -n 's/^Elixir \([0-9][0-9.]*\).*/\1/p' | head -1)
[ -n "$elixir_version" ] || fail "Could not read the Elixir version from 'elixir --version':
$version_text"
printf '%s\n' "$elixir_version" | grep -Eq '^1\.(19|[2-9][0-9])\.' ||
  fail "Elixir 1.19 or later is needed (found $elixir_version)."
echo "    Elixir $elixir_version"

host=$(rustc -vV | sed -n 's/^host: //p')
[ "$host" = "$rust_host" ] ||
  fail "Rust's default toolchain must be $rust_host on this Mac (found '$host'). Run: rustup default stable-$rust_host"
echo "    Rust $(rustc --version | cut -d' ' -f2) ($host)"

tauri_version=$(cargo tauri --version 2>/dev/null) ||
  fail "The Tauri CLI was not found. Run: cargo install tauri-cli --version \"^2\" --locked"
case "$tauri_version" in
  *" 2."*) echo "    $tauri_version" ;;
  *) fail "The Tauri CLI 2.x is needed (found '$tauri_version'). Run: cargo install tauri-cli --version \"^2\" --locked" ;;
esac

# --- 2. Elixir dependencies ---------------------------------------------------
step "Preparing the Elixir project"

export MIX_ENV=prod NOTEPAD_DB=sqlite

if [ "$skip_clean" = 0 ]; then
  for path in priv/static/assets priv/static/cache_manifest.json src-tauri/target/rel; do
    if [ -e "$path" ]; then
      echo "    Removing $path"
      rm -rf "$path"
    fi
  done
fi

run mix local.hex --force --if-missing
run mix local.rebar --force --if-missing
run mix deps.get --only prod
run mix assets.setup

# --- 3. Build -----------------------------------------------------------------
# Tauri runs the release build itself first (beforeBuildCommand in
# src-tauri/tauri.macos.conf.json; mix.exs signs the release's native files),
# then builds the window and signs the app ad hoc.
step "Building the release and the app (this takes a while)"

(cd src-tauri && run cargo tauri build --bundles app)

app=$(ls -td src-tauri/target/release/bundle/macos/*.app 2>/dev/null | head -1 || true)
[ -n "$app" ] || fail "The build finished but no .app was found in src-tauri/target/release/bundle/macos."
echo "    $app"

run codesign --verify --strict --verbose=1 "$app"

# --- 4. Installer package -----------------------------------------------------
step "Making the installer package"

version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")
mkdir -p dist
# In lowercase, like the Linux package. A Mac sees OSNotepad_... as the same file
# and would keep that spelling, so an earlier build of this version goes first.
out="$root/dist/osnotepad_${version}_${arch}.pkg"
rm -f "$out"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/root"
ditto "$app" "$work/root/$(basename "$app")"

# Install to /Applications only: by default macOS Installer would instead
# update a copy of the app it finds anywhere else on the Mac.
run pkgbuild --analyze --root "$work/root" "$work/component.plist"
run /usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "$work/component.plist"

run pkgbuild \
  --root "$work/root" \
  --component-plist "$work/component.plist" \
  --scripts packaging/macos/scripts \
  --identifier in.osworks.osnotepad \
  --version "$version" \
  --install-location /Applications \
  "$out"

# --- 5. Result ----------------------------------------------------------------
size=$(du -k "$out" | awk '{printf "%.1f MB", $1 / 1024}')
printf '\n\033[32mDone: %s (%s)\033[0m\n' "$out" "$size"
echo "Install it by double-clicking it (an administrator password is asked once)."
echo "It is not signed with an Apple Developer ID: see docs/macos-build.md, \"Install\"."
