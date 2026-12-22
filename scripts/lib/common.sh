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

# pass <text>: a check that held, in the end-to-end scripts.
pass() { ok "$*"; }

# --- small tools ------------------------------------------------------------
# free_port: a TCP port nothing listens on.
free_port() { python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
# until_ <seconds> <command…>: retries the command every half second until it succeeds.
until_() {
  local tries=$(($1 * 2)); shift
  for _ in $(seq 1 "$tries"); do "$@" >/dev/null 2>&1 && return 0; sleep 0.5; done
  return 1
}
# head_commit [--dirty]: the commit this checkout is at, 12 characters.
head_commit() { git -C "$ROOT" describe --always --abbrev=12 --exclude='*' "$@"; }

# --- banner -----------------------------------------------------------------
# banner "<what is running>": the AINKRAD wordmark, then a line saying what runs and where.
# Once per ak command, only in a terminal, so logs and machine output (ci-matrix) stay plain.
banner() {
  [ -t 1 ] && [ -z "${AK_BANNER_SHOWN:-}" ] || return 0
  export AK_BANNER_SHOWN=1
  printf '\n%s╔═╗ ╦ ╔╗╔ ╦╔═ ╦═╗ ╔═╗ ╔╦╗\n╠═╣ ║ ║║║ ╠╩╗ ╠╦╝ ╠═╣  ║║\n╩ ╩ ╩ ╝╚╝ ╩ ╩ ╩╚═ ╩ ╩ ═╩╝%s\n' "$BOLD" "$RESET"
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

# Find cargo when it is installed but not on the PATH. Homebrew's rustup is keg-only: its cargo
# lives in $(brew --prefix rustup)/bin, which brew does not link. AK_USER_PATH keeps the PATH as the
# user has it (set once, before any script changes it), so setup can tell them to add the folder.
export AK_USER_PATH="${AK_USER_PATH:-$PATH}"
if ! has cargo; then
  for d in "$HOME/.cargo/bin" /opt/homebrew/opt/rustup/bin /usr/local/opt/rustup/bin; do
    if [ -x "$d/cargo" ]; then PATH="$d:$PATH"; export PATH; break; fi
  done
fi

# The pinned Rust. rustup finds rust-toolchain.toml only in the folder it runs in and the ones
# above, and the file lives in config/rust/ (beside the workspace), not above the parts: so ak
# applies it to every Rust command it runs. CI installs it on first use; locally `ak setup` does.
RUST_TOOLCHAIN_FILE="$ROOT/config/rust/rust-toolchain.toml"
if [ -z "${RUSTUP_TOOLCHAIN:-}" ] && [ -f "$RUST_TOOLCHAIN_FILE" ]; then
  RUSTUP_TOOLCHAIN="$(grep -E '^channel' "$RUST_TOOLCHAIN_FILE" | cut -d'"' -f2)"
  export RUSTUP_TOOLCHAIN
fi
# The commit every build says it is (`ainkrad --version`, `ainkrad core status`), so a stale one shows.
if [ -z "${AINKRAD_COMMIT:-}" ]; then
  AINKRAD_COMMIT="$(head_commit --dirty 2>/dev/null || true)"
  if [ -n "$AINKRAD_COMMIT" ]; then export AINKRAD_COMMIT; else unset AINKRAD_COMMIT; fi
fi
# rust_ready <part>: in CI, install the pinned Rust before a Rust part's first command, so jobs
# that build no Rust don't wait for it.
rust_ready() {
  [ -n "${CI:-}" ] && [ -n "${RUSTUP_TOOLCHAIN:-}" ] && has rustup || return 0
  case "$(kind_of "$1")" in rust|rust-lib|laravel) ;; *) return 0 ;; esac
  rustup toolchain list | grep -q "^$RUSTUP_TOOLCHAIN" ||
    rustup toolchain install "$RUSTUP_TOOLCHAIN" --profile minimal --component clippy --component rustfmt >&2
  rustc --version >&2   # in the log, so it's plain which Rust CI used
}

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
