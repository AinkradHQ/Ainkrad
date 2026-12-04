#!/usr/bin/env bash
# Shared helpers for every script. Source it, never run it:
#   . "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TEMPLATES="$ROOT/scripts/templates"
export ROOT TEMPLATES

# Colour only when a person is watching.
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  BOLD=$'\033[1m' DIM=$'\033[2m' RED=$'\033[31m' GREEN=$'\033[32m' YELLOW=$'\033[33m' BLUE=$'\033[34m' RESET=$'\033[0m'
else
  BOLD='' DIM='' RED='' GREEN='' YELLOW='' BLUE='' RESET=''
fi

# --- messages ---------------------------------------------------------------
step() { printf '%s==>%s %s%s%s\n' "$BLUE" "$RESET" "$BOLD" "$*" "$RESET"; }
info() { printf '    %s\n' "$*"; }
ok()   { printf '  %s✓%s %s\n' "$GREEN" "$RESET" "$*"; }
miss() { printf '  %s✗%s %s\n' "$RED" "$RESET" "$*"; }
warn() { printf '%swarning:%s %s\n' "$YELLOW" "$RESET" "$*" >&2; }
die()  { printf '%serror:%s %s\n' "$RED" "$RESET" "$*" >&2; exit 1; }
hint() { printf '%s%s%s\n' "$DIM" "$*" "$RESET"; }

# --- checks -----------------------------------------------------------------
has()     { command -v "$1" >/dev/null 2>&1; }
require() { has "$1" || die "$1 is not installed${2:+ — install it with: $2}"; }
is_tty()  { [ -t 0 ] && [ -t 1 ]; }

# --- prompts (only used when is_tty) ----------------------------------------
# ask "Question" [default] -> prints the answer
ask() {
  local reply
  read -r -p "$(printf '%s?%s %s%s: ' "$BLUE" "$RESET" "$1" "${2:+ [$2]}")" reply
  printf '%s' "${reply:-${2:-}}"
}

# confirm "Question" -> exit status 0 for yes
confirm() {
  local reply
  read -r -p "$(printf '%s?%s %s [y/N]: ' "$BLUE" "$RESET" "$1")" reply
  [[ "$reply" =~ ^[Yy] ]]
}

# choose "Prompt" option... -> prints the chosen option
choose() {
  local prompt="$1"; shift
  local PS3; PS3="$(printf '%s?%s %s: ' "$BLUE" "$RESET" "$prompt")"
  local choice
  select choice in "$@"; do
    [ -n "$choice" ] && { printf '%s' "$choice"; return; }
    warn "pick a number from the list"
  done </dev/tty   # select draws its menu on stderr; the choice goes to stdout
}

# --- parts ------------------------------------------------------------------
# Every folder with a Makefile under apps/ or packages/<lang>/ is a part.
parts() {
  (cd "$ROOT" && for m in apps/*/Makefile packages/*/*/Makefile; do
    [ -f "$m" ] && dirname "$m"
  done) || true
}

# kind_of <dir> -> the kind of an existing part, read from its files
kind_of() {
  local d="$ROOT/$1"
  if   [ -f "$d/project.yml" ];   then echo swift
  elif [ -f "$d/Package.swift" ]; then echo swift-lib
  elif [ -f "$d/Cargo.toml" ] && grep -q "^laravel-rust" "$d/Cargo.toml"; then echo laravel
  elif [ -f "$d/Cargo.toml" ];    then if [[ $1 == packages/* ]]; then echo rust-lib; else echo rust; fi
  elif [ -f "$d/package.json" ];  then if [[ $1 == packages/* ]]; then echo ts-lib; else echo web; fi
  else echo unknown; fi
}

# --- templates --------------------------------------------------------------
# render <template> <destination>: copies a template, filling {{name}} and {{Name}}.
render() {
  mkdir -p "$(dirname "$2")"
  sed -e "s/{{name}}/${NAME}/g" -e "s/{{Name}}/${PASCAL}/g" "$1" > "$2"
}
