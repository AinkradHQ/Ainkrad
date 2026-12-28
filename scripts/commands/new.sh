#!/usr/bin/env bash
# Start a new part: scaffolds it with its own tool and gives it the standard Makefile.
#
#   ak new                  guided: asks for the kind and the name
#   ak new <kind> <name>    direct
#
# CI picks a new part up by itself — no workflow edits needed.
# shellcheck source=../lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"

# kind | where it goes | what it is
KINDS=(
  "rust|apps|Rust app — a binary in the Cargo workspace (runner, cli)"
  "laravel|apps|Laravel Rust API server, own Cargo workspace (core)"
  "swift|apps|SwiftUI macOS app — XcodeGen project with tests (mac)"
  "web|apps|Web app — Vite + React + TypeScript"
  "rust-lib|packages/rust|Shared Rust crate, named ainkrad-<name>"
  "swift-lib|packages/swift|Shared Swift package, named Ainkrad<Name>"
  "ts-lib|packages/ts|Shared web package, named @ainkrad/<name>"
)
kind_field() { local k; for k in "${KINDS[@]}"; do [ "${k%%|*}" = "$1" ] && { echo "$k" | cut -d'|' -f"$2"; return; }; done; }

usage() {
  sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'
  echo; echo "Kinds:"
  local k; for k in "${KINDS[@]}"; do printf '  %-10s %s\n' "${k%%|*}" "$(echo "$k" | cut -d'|' -f3)"; done
}
[[ "${1:-}" =~ ^(-h|--help|help)$ ]] && { usage; exit 0; }

KIND="${1:-}"; NAME="${2:-}"

# Guided mode: fill in whatever is missing.
if [ -z "$KIND" ] || [ -z "$NAME" ]; then
  is_tty || { usage; exit 1; }
  if [ -z "$KIND" ]; then
    labels=(); for k in "${KINDS[@]}"; do labels+=("$(printf '%-10s %s' "${k%%|*}" "$(echo "$k" | cut -d'|' -f3)")"); done
    echo; step "What do you want to add?"
    KIND="$(choose "Kind" "${labels[@]}")"; KIND="${KIND%% *}"
  fi
  [ -n "$NAME" ] || NAME="$(ask "Name (lowercase, e.g. runner)")"
fi

[ -n "$(kind_field "$KIND" 1)" ] || die "unknown kind '$KIND' — run: ak new --help"
[[ "$NAME" =~ ^[a-z][a-z0-9-]*$ ]] || die "name must be lowercase-kebab, like 'runner' or 'design-kit'"

PASCAL="$(echo "$NAME" | awk -F- '{for(i=1;i<=NF;i++) printf toupper(substr($i,1,1)) substr($i,2)}')"
DIR="$(kind_field "$KIND" 2)/$NAME"
export NAME PASCAL

cd "$ROOT" || exit 1
# An existing folder is fine only while it is the empty placeholder.
if [ -d "$DIR" ]; then
  [ -z "$(find "$DIR" -mindepth 1 ! -name .gitkeep -print -quit)" ] || die "$DIR already has content"
fi

if is_tty && [ -z "${2:-}" ]; then
  echo; info "Kind:   $KIND"; info "Folder: $DIR"; echo
  confirm "Create it" || die "cancelled"
fi

# Root config for a language is created the first time a part of that language is added.
ensure_root() {
  local f; for f in "$@"; do
    [ -e "$ROOT/$f" ] && continue
    mkdir -p "$(dirname "$ROOT/$f")" && cp "$TEMPLATES/root/$f" "$ROOT/$f" && ok "added $f"
  done
}
# Copies every template file of the kind, filling placeholders in names and contents.
render_kind() {
  local src rel
  while IFS= read -r src; do
    rel="${src#"$TEMPLATES/kinds/$KIND/"}"
    rel="${rel//\{\{name\}\}/$NAME}"; rel="${rel//\{\{Name\}\}/$PASCAL}"
    render "$src" "$DIR/$rel"
  done < <(find "$TEMPLATES/kinds/$KIND" -type f)
}

step "Creating $DIR ($KIND)"
rm -rf "$DIR"

case "$KIND" in
  rust|rust-lib)
    require cargo "brew install rustup && rustup-init"
    ensure_root config/rust/Cargo.toml config/rust/rust-toolchain.toml
    cargo new "$([ "$KIND" = rust ] && echo --bin || echo --lib)" --vcs none --quiet --name "ainkrad-$NAME" "$DIR"
    # The workspace isn't above the crate, so cargo doesn't join them: list it there, and point
    # it back (apps/x -> ../.., packages/rust/x -> ../../..).
    sed -i.bak -e "s|^members = \[|members = [\"../../$DIR\", |" -e "s|, \]|]|" config/rust/Cargo.toml && rm config/rust/Cargo.toml.bak
    up=".."; slashes="${DIR//[!\/]/}"
    for ((i = 0; i < ${#slashes}; i++)); do up="../$up"; done
    sed -i.bak "/^name = /a\\
workspace = \"$up/config/rust\"
" "$DIR/Cargo.toml" && rm "$DIR/Cargo.toml.bak"
    ;;
  laravel)
    require laravel "curl -fsSL https://laravel.com/install.sh | sh"
    # Laravel Rust keeps its own Cargo workspace; only the Rust pin is shared.
    ensure_root config/rust/rust-toolchain.toml
    (cd apps && laravel new "$NAME" --rust)
    rm -rf "$DIR/.git"   # the monorepo owns version control
    # The repo keeps one .gitignore and rustfmt defaults. Its AI files (.agents/, AGENTS.md,
    # CLAUDE.md), .cargo/ and storage/ stay on disk for local use; the root .gitignore skips them.
    rm -f "$DIR"/{.gitattributes,.gitignore,rustfmt.toml}
    ;;
  swift)
    require xcodegen "brew install xcodegen"
    ensure_root .swift-format
    ;;
  swift-lib)
    require swift "install Xcode"
    ensure_root .swift-format
    mkdir -p "$DIR"
    (cd "$DIR" && swift package init --type library --name "Ainkrad$PASCAL" --enable-swift-testing --disable-xctest >/dev/null \
      && swift format -i -r Sources Tests)   # bring the template to the repo style
    ;;
  web)
    require pnpm "brew install pnpm"
    ensure_root pnpm-workspace.yaml
    (cd apps && pnpm create vite "$NAME" --template react-ts --no-interactive >/dev/null)
    (cd "$DIR" && pnpm pkg set name="@ainkrad/$NAME")
    ;;
  ts-lib)
    require pnpm "brew install pnpm"
    ensure_root pnpm-workspace.yaml
    ;;
esac
render_kind

ok "created $DIR"
echo
hint "Next:"
case "$DIR" in
  apps/*) hint "  ak dev $NAME     run it" ;;
  *)      hint "  Use it from an app by its path: $DIR" ;;
esac
hint "  ak test $NAME    test it"
