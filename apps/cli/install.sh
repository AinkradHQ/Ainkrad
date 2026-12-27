#!/bin/sh
# Installs Ainkrad from the latest release, in one line:
#
#   curl -fsSL https://ainkrad.io/install | sh
#
# (ainkrad.io/install redirects to this file in the latest GitHub release.)
#
# It puts the ainkrad command in ~/.ainkrad/bin and on PATH. On a Linux server it then installs
# Core (sudo ainkrad core install), which asks for Core's domain and ends with a pair code; on a
# Mac, the Ainkrad app (it updates itself from then on).
# `--no-core` installs only the command: the one-line machine join (Core's /j/<code>) uses it.
#
# Everything is inside main, called on the last line, so a download cut short runs nothing.
set -eu

RELEASES="${AINKRAD_RELEASES:-https://github.com/AinkradHQ/Ainkrad/releases/latest/download}"
DIR="$HOME/.ainkrad/bin"

fail() {
  echo "error: $*" >&2
  exit 1
}

# New shells find ainkrad: one line in each profile file the user has, added once.
on_path() {
  line="export PATH=\"$DIR:\$PATH\" # ainkrad"
  for rc in "$HOME/.profile" "$HOME/.bashrc" "$HOME/.zshrc"; do
    [ "$rc" = "$HOME/.profile" ] || [ -f "$rc" ] || continue
    grep -qs '# ainkrad$' "$rc" || printf '\n%s\n' "$line" >>"$rc"
  done
}

# The Mac app, checked against the same SHA256SUMS, into /Applications (or ~/Applications). One that
# is there already is left alone: it updates itself.
app() {
  zip="Ainkrad-macos-$arch.zip"
  for apps in /Applications "$HOME/Applications"; do
    if [ -d "$apps/Ainkrad.app" ]; then
      echo "Ainkrad is in $apps already; it updates itself."
      return 0
    fi
  done
  grep " $zip\$" "$1/SHA256SUMS" >"$1/app-expected" || {
    echo "This release has no app for this Mac ($arch)."
    return 0
  }
  echo "Downloading $zip..."
  curl -fsSL "$RELEASES/$zip" -o "$1/$zip" || fail "Couldn't download $zip."
  (cd "$1" && $check app-expected >/dev/null) || fail "The app download is damaged. Try again."
  apps=/Applications
  [ -w "$apps" ] || { apps="$HOME/Applications" && mkdir -p "$apps"; }
  ditto -x -k "$1/$zip" "$apps"
  echo "Installed Ainkrad in $apps. Open it to connect to your Core."
}

main() {
  core=yes
  [ "${1:-}" = "--no-core" ] && core=no
  case "$(uname -s)" in
    Darwin) os=macos core=no ;;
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
  # Intact, against the release's sums; the signed latest.json is what updates check.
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
  on_path
  if [ "$os" = macos ] && [ "${1:-}" != "--no-core" ]; then
    app "$tmp"
  fi
  if [ "$core" = no ]; then
    echo "Installed ainkrad. Open a new terminal to use it."
    return 0
  fi
  [ "$(id -u)" = 0 ] && run= || run=sudo
  # The script itself arrives on stdin (curl | sh), so Core's questions read the terminal.
  if (true </dev/tty) 2>/dev/null; then
    $run "$DIR/ainkrad" core install </dev/tty
  else
    echo "To install Core:  sudo $DIR/ainkrad core install --domain core.example.com"
  fi
}

main "$@"
