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

# --- banner -----------------------------------------------------------------
# banner "<what is running>": the AINKRAD wordmark in the brand's aurora gradient (teal → violet
# → peach), then a line saying what runs and where. Once per ak command, only in a terminal, so
# logs and machine output (ci-matrix) stay plain.
banner() {
  [ -t 1 ] && [ -z "${AK_BANNER_SHOWN:-}" ] || return 0
  export AK_BANNER_SHOWN=1
  # One letter per entry, its five rows separated by "|".
  local letters=(
    " █████  |██   ██ |███████ |██   ██ |██   ██ "
    "██ |██ |██ |██ |██ "
    "███    ██ |████   ██ |██ ██  ██ |██  ██ ██ |██   ████ "
    "██   ██ |██  ██  |█████   |██  ██  |██   ██ "
    "██████  |██   ██ |██████  |██   ██ |██   ██ "
    " █████  |██   ██ |███████ |██   ██ |██   ██ "
    "██████  |██   ██ |██   ██ |██   ██ |██████  "
  )
  # Aurora stops per letter: teal 3FE0D0 → violet 7B61FF → peach FFB199.
  local rgb=("63;224;208" "83;182;224" "103;139;240" "123;97;255" "167;124;221" "211;150;187" "255;177;153")
  local c256=(80 74 69 99 140 175 217) colours=() rows i r line
  for i in 0 1 2 3 4 5 6; do
    if [ -z "$RESET" ]; then colours[i]=""
    elif [[ "${COLORTERM:-}" =~ truecolor|24bit ]]; then colours[i]=$'\033[38;2;'"${rgb[$i]}m"
    else colours[i]=$'\033[38;5;'"${c256[$i]}m"; fi
  done
  echo
  for r in 0 1 2 3 4; do
    line=""
    for i in 0 1 2 3 4 5 6; do
      IFS='|' read -r -a rows <<<"${letters[$i]}"
      line+="${colours[$i]}${rows[$r]}"
    done
    printf '%s%s\n' "$line" "$RESET"
  done
  printf '%s%s%s\n\n' "$DIM" "$1" "$RESET"
}

# host: "macOS 27.2.1 · arm64" or "Linux 7.0.0 · x86_64".
host() {
  if [ "$(uname -s)" = Darwin ]; then echo "macOS $(sw_vers -productVersion) · $(uname -m)"
  else echo "$(uname -s) $(uname -r | cut -d- -f1) · $(uname -m)"; fi
}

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

# --- Settings: one root .env feeds every app --------------------------------------------------
# The root .env (git-ignored) holds every setting of every app. An app that takes settings has a
# committed .env.example: its keys are what the app reads. sync_env writes the app's .env from
# it, taking each value from the root .env and falling back to the example's default.

# ensure_root_env: create the root .env from .env.example on first use, with a fresh APP_KEY.
ensure_root_env() {
  [ -f "$ROOT/.env" ] && return 0
  [ -f "$ROOT/.env.example" ] || die "no .env.example at the repo root"
  cp "$ROOT/.env.example" "$ROOT/.env"
  if grep -q '^APP_KEY=$' "$ROOT/.env"; then
    sed -i.bak "s|^APP_KEY=$|APP_KEY=base64:$(openssl rand -base64 32)|" "$ROOT/.env" && rm "$ROOT/.env.bak"
  fi
  ok "created .env from .env.example — edit it to change any app's settings"
}

# sync_env <dir>: write <dir>/.env from the root .env, for an app with a .env.example.
# ponytail: one value per key for all apps; add per-app overrides when two apps need different values.
sync_env() {
  local dir="$ROOT/$1" line key
  [ -f "$dir/.env.example" ] || return 0
  ensure_root_env
  {
    echo "# Written by ak from the root .env. Edit that file; this one is overwritten."
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in
        [A-Za-z_]*=*)
          key="${line%%=*}"
          if grep -q "^$key=" "$ROOT/.env"; then
            echo "$key=$(grep "^$key=" "$ROOT/.env" | tail -1 | cut -d= -f2-)"
          else
            warn "$key is not in the root .env; $1 uses its default from .env.example"
            echo "$line"
          fi ;;
        *) echo "$line" ;;
      esac
    done < "$dir/.env.example"
  } > "$dir/.env.tmp" && mv "$dir/.env.tmp" "$dir/.env"
}
