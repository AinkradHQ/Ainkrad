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
  ainkrad=$(find_ainkrad) || install_ainkrad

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

# The release's installer, the same one people run by hand, puts ainkrad in ~/.ainkrad/bin.
install_ainkrad() {
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  curl -fsSL "$RELEASES/install.sh" -o "$tmp/install.sh" || fail "Couldn't download the installer."
  sh "$tmp/install.sh" --no-core
  rm -rf "$tmp" # the join replaces this shell, so the trap would never run
  ainkrad="$HOME/.ainkrad/bin/ainkrad"
}

main
