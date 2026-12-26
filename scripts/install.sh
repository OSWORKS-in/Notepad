#!/usr/bin/env bash
# Installs or updates OSNotepad on Debian, aBCOS and Ubuntu (64-bit PC).
#
# From the latest release (every release has its own copy of this script):
#
#   wget -qO- https://github.com/OSWORKS-in/Notepad/releases/latest/download/install.sh | bash
#
# With a .deb that is already on this computer:
#
#   bash scripts/install.sh dist/osnotepad_0.7.0_amd64.deb
#
# apt reads a .deb as its own limited user, _apt, which cannot look inside a
# private home folder; apt then ends with a notice that looks like an error. So
# the .deb is installed from a temporary folder in /tmp that apt can read, and
# the folder is deleted afterwards. Notes, users and backups are kept.
set -euo pipefail

# The release workflow fills the version in (.github/workflows/release.yml).
VERSION="{{VERSION}}"
RELEASES="https://github.com/OSWORKS-in/Notepad/releases"

work=""

cleanup() {
  if [ -n "$work" ]; then rm -rf "$work"; fi
}

fail() {
  printf '\n%s\n' "$*" >&2
  exit 1
}

as_root() {
  if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi
}

# download URL FILE
download() {
  if command -v curl >/dev/null 2>&1; then
    curl -fL --retry 3 --progress-bar -o "$2" "$1"
  elif command -v wget >/dev/null 2>&1; then
    wget -q --show-progress -O "$2" "$1"
  else
    fail "Downloading needs curl or wget. Install one first: sudo apt install wget"
  fi
}

apt_get() {
  as_root env DEBIAN_FRONTEND=noninteractive \
    apt-get -o DPkg::Lock::Timeout=120 -o Dpkg::Use-Pty=0 "$@" </dev/null
}

main() {
  [ $# -le 1 ] || fail "Give one .deb file, or none to download OSNotepad."

  if ! command -v apt-get >/dev/null 2>&1 || ! command -v dpkg >/dev/null 2>&1; then
    fail "This script is for Debian, aBCOS and Ubuntu. For Windows and macOS, see $RELEASES/latest"
  fi
  [ "$(dpkg --print-architecture)" = amd64 ] || fail "OSNotepad needs a 64-bit PC (amd64)."
  if [ "$(id -u)" != 0 ] && ! command -v sudo >/dev/null 2>&1; then
    fail "Installing needs administrator rights. Run this script as root."
  fi

  trap cleanup EXIT
  trap 'exit 130' INT TERM HUP
  work=$(mktemp -d /tmp/osnotepad-install.XXXXXXXX)
  chmod 755 "$work"

  local deb name=""
  if [ $# = 1 ]; then
    [ -f "$1" ] || fail "The file was not found: $1"
    deb="$work/osnotepad.deb"
    cp -- "$1" "$deb"
  else
    case "$VERSION" in
      *[!0-9.]*) fail "Give the .deb to install: bash scripts/install.sh dist/osnotepad_<version>_amd64.deb" ;;
    esac
    name="osnotepad_${VERSION}_amd64.deb"
    deb="$work/$name"
    echo "Downloading OSNotepad $VERSION..."
    download "$RELEASES/download/v$VERSION/$name" "$deb" &&
      download "$RELEASES/download/v$VERSION/$name.sha256" "$deb.sha256" 2>/dev/null ||
      fail "The download failed. Check the internet connection and try again."
    (cd "$work" && sha256sum --status -c "$name.sha256") ||
      fail "The download is damaged: it does not match its checksum. Nothing was installed. Try again."
  fi
  chmod 644 "$deb"

  local package version installed
  if ! package=$(dpkg-deb -f "$deb" Package 2>/dev/null) ||
    ! dpkg-deb --fsys-tarfile "$deb" >/dev/null 2>&1; then
    fail "This is not a complete .deb file: ${1:-$name}. Nothing was installed."
  fi
  [ "$package" = osnotepad ] ||
    fail "This is not a package of OSNotepad 0.6.0 or later (it is '$package'). Nothing was installed."
  version=$(dpkg-deb -f "$deb" Version)

  # Going back would delete the notes or leave them unreadable.
  installed=$(dpkg-query -W -f '${db:Status-Status} ${Version}' osnotepad 2>/dev/null || true)
  case "$installed" in
    "installed "*) installed=${installed#installed } ;;
    *) installed="" ;;
  esac
  if [ -n "$installed" ] && dpkg --compare-versions "$version" lt "$installed"; then
    fail "OSNotepad $installed is already installed, and it is newer than $version. Nothing was changed."
  fi

  # Ask for the password here, so that its question is not lost in the log.
  if [ "$(id -u)" != 0 ]; then
    sudo -v || fail "Installing needs administrator rights. Nothing was installed."
  fi

  echo "Installing OSNotepad $version (this can take a few minutes)..."
  local log="$work/apt.log"
  # Another program's broken package source must not stop this install.
  apt_get update >"$log" 2>&1 || true
  if ! apt_get install -y --reinstall "$deb" >>"$log" 2>&1; then
    # The package stops an update from 0.5.0 or earlier while the app is open.
    if grep -q '^OSNotepad is open' "$log"; then
      fail "OSNotepad is open. Close it on every account of this computer, then run this again."
    fi
    cat "$log" >&2
    fail "OSNotepad was not installed. The reason is in the lines above."
  fi
  # What the package itself has to say, such as an old folder it left alone.
  grep '^osnotepad: ' "$log" || true

  echo
  echo "OSNotepad $version is installed. Open it from the applications menu, or run: osnotepad"
  if [ -n "$installed" ]; then
    echo "If it was open during the update, close it and open it again."
  fi
}

# Last line on purpose: a script that arrives only in part does nothing.
main "$@"
