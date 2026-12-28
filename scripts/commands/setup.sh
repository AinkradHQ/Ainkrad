#!/usr/bin/env bash
# Check this computer is ready to work on the repo, then offer to fix what is missing.
#
#   ./ak setup          first time (it puts ak on your PATH); then: ak setup
#   ak setup --check    report only; exit 1 if something needed is missing
#
# Tools are checked for the kinds of parts the repo has today; the rest show as "later".
# shellcheck source=../lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
[[ "${1:-}" =~ ^(-h|--help|help)$ ]] && { sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
CHECK_ONLY=$([ "${1:-}" = --check ] && echo 1 || echo 0)
cd "$ROOT" || exit 1

# tool; level; used by (kinds, or "all"); Homebrew formula; apt package; other install; what it does
#   level: need = required once a part uses it, recommend = CI runs it, optional = rarely used
TOOLS=(
  "git;need;all;git;git;;version control"
  "make;need;all;;make;xcode-select --install;runs each part's Makefile"
  "rustup;need;rust rust-lib laravel;rustup;rustup;curl -sSf https://sh.rustup.rs | sh;installs the pinned Rust"
  "docker;need;laravel;;docker.io;Install Docker Desktop;runs the dev Postgres"
  "xcodegen;need;swift;xcodegen;;;generates Xcode projects"
  "xcodebuild;need;swift swift-lib;;;Install Xcode from the App Store;builds Swift parts"
  "node;need;web ts-lib;node;nodejs;;runs web parts"
  "pnpm;need;web ts-lib;pnpm;;npm install -g pnpm;web package manager"
  "shellcheck;recommend;all;shellcheck;shellcheck;;lints the scripts, as CI does"
  "cargo-deny;recommend;rust rust-lib laravel;cargo-deny;;cargo install --locked cargo-deny;audits Rust dependencies, as CI does"
  "laravel;optional;laravel;;;curl -fsSL https://laravel.com/install.sh | sh;only for: ak new laravel"
)

KINDS=" all $(for p in $(parts); do kind_of "$p"; done | sort -u | tr '\n' ' ')"
used() { local k; for k in $1; do [[ "$KINDS" == *" $k "* ]] && return 0; done; return 1; }
# The first dotted number in the first lines of --version (shellcheck puts it on line 2).
version() { { "$1" --version 2>/dev/null || "$1" -version 2>/dev/null; } | head -3 | grep -oE '[0-9]+(\.[0-9]+)+' | head -1; }

# row <state> <name> <value> <note>: one aligned line. state: ok | bad | warn | off
row() {
  local mark colour
  case "$1" in
    ok)   mark='✓' colour="$GREEN" ;;
    bad)  mark='✗' colour="$RED" ;;
    warn) mark='!' colour="$YELLOW" ;;
    *)    mark='·' colour="$DIM" ;;
  esac
  if [ "$1" = off ]; then
    printf '  %s%s  %-12s %-12s %s%s\n' "$DIM" "$mark" "$2" "$3" "$4" "$RESET"
  else
    printf '  %s%s%s  %-12s %-12s %s%s%s\n' "$colour" "$mark" "$RESET" "$2" "$3" "$DIM" "$4" "$RESET"
  fi
}
section() { printf '%s%s%s\n' "$BOLD" "$1" "$RESET"; }

# Fixes found along the way: what to do, and the command that does it ("" = by hand).
FIX_TEXT=() FIX_CMD=() BREW=() APT=() blocking=0
fix() { FIX_TEXT+=("$1"); FIX_CMD+=("${2:-}"); }

banner "setup  ·  $(host)"

# --- tools ------------------------------------------------------------------
section "Tools"
for t in "${TOOLS[@]}"; do
  IFS=';' read -r tool level kinds formula apt manual what <<<"$t"
  if has "$tool"; then
    row ok "$tool" "$(version "$tool")" "$what"
  elif [ "$level" = optional ] || ! used "$kinds"; then
    row off "$tool" "" "$( [ "$level" = optional ] && echo "$what" || echo "later, for: $kinds")"
  else
    if [ "$level" = need ]; then row bad "$tool" "missing" "$what"; blocking=1
    else row warn "$tool" "missing" "$what"; fi
    # Homebrew on a Mac (or wherever it is installed), apt on Debian/Ubuntu, else the tool's own way.
    if [ -n "$formula" ] && { has brew || [ "$(uname -s)" = Darwin ]; }; then BREW+=("$formula")
    elif [ -n "$apt" ] && has apt-get; then APT+=("$apt")
    elif [[ "$manual" == Install\ * ]]; then fix "$manual"
    elif [ -n "$manual" ]; then fix "Install $tool" "$manual"
    else fix "Install $tool"; fi
  fi
done
[ "${#BREW[@]}" -gt 0 ] && fix "Install with Homebrew: ${BREW[*]}" "brew install ${BREW[*]}"
[ "${#APT[@]}" -gt 0 ] && fix "Install with apt: ${APT[*]}" "sudo apt-get install -y ${APT[*]}"

# --- the pinned Rust --------------------------------------------------------
if [ -f config/rust/rust-toolchain.toml ] && has rustup; then
  echo; section "Rust"
  channel="$(grep -E '^channel' config/rust/rust-toolchain.toml | cut -d'"' -f2)"
  if rustup toolchain list 2>/dev/null | grep -q "^$channel"; then
    row ok toolchain "$channel" "from config/rust/rust-toolchain.toml, with clippy and rustfmt"
  else
    row bad toolchain "missing" "config/rust/rust-toolchain.toml pins $channel"; blocking=1
    fix "Install Rust $channel" "rustup toolchain install $channel --component clippy --component rustfmt"
  fi
  if ! has cargo; then
    row bad cargo "missing" "rustup is installed, but no cargo was found"; blocking=1
    fix "Install Rust's default toolchain" "rustup default stable"
  else
    dir="$(dirname "$(command -v cargo)")"
    case ":$AK_USER_PATH:" in
      *":$dir:"*) row ok cargo "on PATH" "$dir" ;;
      *) row warn cargo "not on PATH" "ak finds it; add it to use cargo directly"
         fix "Add $dir to your PATH, then open a new terminal" \
           "echo 'export PATH=\"$dir:\$PATH\"' >> ~/.$(basename "${SHELL:-bash}")rc" ;;
    esac
  fi
fi

# --- this checkout ----------------------------------------------------------
echo; section "Project"
n="$(parts | grep -c . || true)"
row ok parts "$n" "$(parts | sed 's|.*/||' | paste -sd ' ' -)"

if [ -f .env.example ]; then
  if [ -f .env ]; then
    row ok settings ".env" "the root .env; apps get theirs from it"
  else
    row warn settings "no .env" "created from .env.example on first run"
    fix "Create the root .env, with a fresh APP_KEY" "ak env"
  fi
fi

if used laravel; then
  if ! has docker; then
    row off postgres "" "needs Docker"
  elif ! docker info >/dev/null 2>&1; then
    row warn postgres "stopped" "Docker is not running"
    fix "Start Docker Desktop, then: ak db"
  elif docker exec ainkrad-pg pg_isready -q -U postgres >/dev/null 2>&1; then
    row ok postgres "running" "127.0.0.1:5432, database ainkrad"
  else
    row warn postgres "stopped" "Core's tests and dev server need it"
    fix "Start the dev Postgres" "ak db"
  fi
fi

# ak on the PATH, so commands run from any folder in the repo.
# shellcheck disable=SC2088 # ~ is shown to the user and expanded by the shell that runs the fix
bin="$HOME/.local/bin" rc="~/.$(basename "${SHELL:-bash}")rc"
path_fix() { fix "Add ~/.local/bin to your PATH, then open a new terminal" "echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> $rc"; }
if [ "$(command -v ak 2>/dev/null)" = "$bin/ak" ]; then
  row ok ak "on PATH" "run it from any folder in the repo"
else
  if [ -e "$bin/ak" ]; then
    # shellcheck disable=SC2088 # text, not a path
    row warn ak "not on PATH" "~/.local/bin is not on your PATH"
  else
    row warn ak "missing" "so you can type ak instead of ./ak"
    fix "Put ak in ~/.local/bin" "mkdir -p ~/.local/bin && ln -sf $ROOT/ak ~/.local/bin/ak"
  fi
  case ":$PATH:" in *":$bin:"*) ;; *) path_fix ;; esac
fi

# --- summary ----------------------------------------------------------------
echo
if [ "${#FIX_TEXT[@]}" -eq 0 ]; then
  printf '%s✓ Ready.%s Next: %sak test%s, or %sak dev <app>%s\n' \
    "$GREEN$BOLD" "$RESET" "$BOLD" "$RESET" "$BOLD" "$RESET"
  exit 0
fi

printf '%s%d to fix%s%s\n' "$YELLOW$BOLD" "${#FIX_TEXT[@]}" "$RESET" \
  "$( [ "$blocking" = 1 ] && echo "  (parts can't build until the ✗ items are done)")"
for i in "${!FIX_TEXT[@]}"; do
  printf '  %d. %s\n' "$((i + 1))" "${FIX_TEXT[$i]}"
  [ -n "${FIX_CMD[$i]}" ] && printf '     %s%s%s\n' "$DIM" "${FIX_CMD[$i]}" "$RESET"
done

runnable=()
for i in "${!FIX_CMD[@]}"; do [ -n "${FIX_CMD[$i]}" ] && runnable+=("${FIX_CMD[$i]}"); done
if [ "$CHECK_ONLY" = 0 ] && is_tty && [ "${#runnable[@]}" -gt 0 ]; then
  echo
  if confirm "Run the ${#runnable[@]} command(s) above now"; then
    for c in "${runnable[@]}"; do
      [[ "$c" == brew* ]] && ! has brew && { warn "Homebrew is missing: https://brew.sh"; continue; }
      step "$c"; PATH="$ROOT:$PATH" bash -c "$c"
    done
    echo; hint "Run ak setup again to confirm."
  fi
fi
[ "$blocking" = 0 ]
