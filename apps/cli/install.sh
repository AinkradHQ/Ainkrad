#!/bin/sh
# Installs the ainkrad command from the latest release into ~/.ainkrad/bin:
#
#   curl -fsSL https://github.com/AinkradHQ/Ainkrad/releases/latest/download/install.sh | sh
#
# On Linux the release carries Core beside it, so `sudo ~/.ainkrad/bin/ainkrad core install`
# runs next. The one-line machine join (Core's /j/<code>) runs this too when ainkrad is missing.
#
# Everything is inside main, called on the last line, so a download cut short runs nothing.
set -eu

RELEASES="${AINKRAD_RELEASES:-https://github.com/AinkradHQ/Ainkrad/releases/latest/download}"
DIR="$HOME/.ainkrad/bin"

fail() {
  echo "error: $*" >&2
  exit 1
}

main() {
  case "$(uname -s)" in
    Darwin) os=macos ;;
    Linux) os=linux ;;
    *) fail "Ainkrad runs on macOS and Linux." ;;
  esac
  case "$(uname -m)" in
    arm64 | aarch64) arch=arm64 ;;
    x86_64 | amd64) arch=x64 ;;
    *) fail "This processor ($(uname -m)) isn't supported." ;;
  esac
  asset="ainkrad-$os-$arch.tar.gz"

  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  echo "Downloading $asset..."
  curl -fsSL "$RELEASES/$asset" -o "$tmp/$asset" || fail "Couldn't download $asset."
  curl -fsSL "$RELEASES/SHA256SUMS" -o "$tmp/SHA256SUMS" || fail "Couldn't download SHA256SUMS."
  grep " $asset\$" "$tmp/SHA256SUMS" >"$tmp/expected" || fail "SHA256SUMS doesn't list $asset."
  # ponytail: checks the download is intact, not who made it; verify a signature once releases are signed.
  if command -v sha256sum >/dev/null 2>&1; then check="sha256sum -c"; else check="shasum -a 256 -c"; fi
  (cd "$tmp" && $check expected >/dev/null) || fail "The download is damaged. Try again."

  mkdir -p "$tmp/unpacked" "$DIR"
  tar -xzf "$tmp/$asset" -C "$tmp/unpacked"
  # Everything it carries goes side by side: ainkrad, and on Linux ainkrad-core and its SHA256SUMS.
  for file in "$tmp/unpacked"/*; do
    case "$file" in
      */SHA256SUMS) install -m 0644 "$file" "$DIR/" ;;
      *) install -m 0755 "$file" "$DIR/" ;;
    esac
  done
  echo "Installed ainkrad in $DIR."
}

main
