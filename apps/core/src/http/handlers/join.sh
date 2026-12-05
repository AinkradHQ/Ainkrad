#!/bin/sh
# Joins this computer to an Ainkrad Core. The Core serves it at /j/<code> with its address and
# the code filled in, so the whole setup is: curl -fsSL <core>/j/<code> | sh
#
# Everything is inside main, called on the last line, so a download cut short runs nothing.
set -eu

CORE='{{core}}'
CODE='{{code}}'
RELEASES='https://github.com/AinkradHQ/Ainkrad/releases/latest/download'

fail() {
  echo "error: $*" >&2
  exit 1
}

main() {
  case "$(uname -s)" in
    Darwin) os=macos ;;
    Linux) os=linux ;;
    *) fail "Ainkrad machines run on macOS and Linux." ;;
  esac
  case "$(uname -m)" in
    arm64 | aarch64) arch=arm64 ;;
    x86_64 | amd64) arch=x64 ;;
    *) fail "This processor ($(uname -m)) isn't supported." ;;
  esac

  ainkrad=$(find_ainkrad) || install_ainkrad "ainkrad-$os-$arch.tar.gz"

  exec "$ainkrad" machine join "$CORE" --code "$CODE"
}

# An ainkrad that can join: ours in ~/.ainkrad/bin first, then each one on PATH in order.
# Another program called ainkrad (like the old Homebrew one) has no `machine join --code`, so
# it is skipped.
find_ainkrad() {
  old_ifs=$IFS
  IFS=:
  # shellcheck disable=SC2086 # PATH is split on ":" on purpose.
  set -- "$HOME/.ainkrad/bin" $PATH
  IFS=$old_ifs
  for folder in "$@"; do
    candidate="${folder:-.}/ainkrad"
    if [ -x "$candidate" ] && "$candidate" machine join --help </dev/null 2>/dev/null | grep -q -- '--code'; then
      echo "$candidate"
      return 0
    fi
  done
  return 1
}

install_ainkrad() {
  asset=$1
  dir="$HOME/.ainkrad/bin"
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  echo "Downloading $asset..."
  curl -fsSL "$RELEASES/$asset" -o "$tmp/$asset" || fail "Couldn't download $asset."
  curl -fsSL "$RELEASES/SHA256SUMS" -o "$tmp/SHA256SUMS" || fail "Couldn't download SHA256SUMS."
  grep " $asset\$" "$tmp/SHA256SUMS" >"$tmp/expected" || fail "SHA256SUMS doesn't list $asset."
  # ponytail: checks the download is intact, not who made it; verify a signature once releases are signed.
  if command -v sha256sum >/dev/null 2>&1; then check="sha256sum -c"; else check="shasum -a 256 -c"; fi
  (cd "$tmp" && $check expected >/dev/null) || fail "The download is damaged. Try again."
  tar -xzf "$tmp/$asset" -C "$tmp"
  mkdir -p "$dir"
  install -m 0755 "$tmp/ainkrad" "$dir/ainkrad"
  ainkrad="$dir/ainkrad"
  echo "Installed ainkrad in $dir. To run it yourself, add that folder to your PATH."
}

main
