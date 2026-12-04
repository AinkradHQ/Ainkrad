#!/usr/bin/env bash
# Check the tools each kind of part needs, and offer to install the missing ones.
#
#   scripts/run.sh setup            check, then offer to install what is missing
#   scripts/run.sh setup --check    check only (exit 1 if a needed tool is missing)
#
# A tool counts as "needed" once the repo has a part that uses it.
# shellcheck source=../lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
[[ "${1:-}" =~ ^(-h|--help|help)$ ]] && { sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
CHECK_ONLY=$([ "${1:-}" = --check ] && echo 1 || echo 0)

# tool | used by kinds | Homebrew formula (empty: manual install) | manual install hint
TOOLS=(
  "git|all|git|"
  "make|all||xcode-select --install"
  "rustup|rust rust-lib laravel|rustup|then run: rustup-init"
  "laravel|laravel||curl -fsSL https://laravel.com/install.sh | sh"
  "xcodegen|swift|xcodegen|"
  "xcodebuild|swift swift-lib||install Xcode from the App Store"
  "node|laravel web ts-lib|node|"
  "pnpm|web ts-lib|pnpm|"
)

used_kinds=" all $(for p in $(parts); do kind_of "$p"; done | sort -u | tr '\n' ' ')"
needed() { local k; for k in $1; do [[ "$used_kinds" == *" $k "* ]] && return 0; done; return 1; }
version() { { "$1" --version 2>/dev/null || "$1" -version 2>/dev/null; } | head -1 | grep -oE '[0-9]+(\.[0-9]+)+' | head -1; }

step "Checking tools"
missing_needed=0; to_brew=()
for t in "${TOOLS[@]}"; do
  IFS='|' read -r tool kinds formula manual <<<"$t"
  if has "$tool"; then
    ok "$(printf '%-11s %s' "$tool" "$(version "$tool")")"
  elif needed "$kinds"; then
    miss "$(printf '%-11s needed by: %s' "$tool" "$kinds")"
    missing_needed=1
    if [ -n "$formula" ]; then to_brew+=("$formula"); else info "install: $manual"; fi
  else
    printf '  %s-%s %-11s %snot needed yet (for: %s)%s\n' "$DIM" "$RESET" "$tool" "$DIM" "$kinds" "$RESET"
  fi
done

if [ -f "$ROOT/rust-toolchain.toml" ] && has rustup; then
  (cd "$ROOT" && rustup show active-toolchain >/dev/null 2>&1) && ok "Rust toolchain from rust-toolchain.toml installed"
fi

if [ "${#to_brew[@]}" -gt 0 ] && [ "$CHECK_ONLY" = 0 ] && is_tty && has brew; then
  echo
  if confirm "Install with Homebrew: ${to_brew[*]}"; then
    brew install "${to_brew[@]}"
    [[ " ${to_brew[*]} " == *" rustup "* ]] && info "now run: rustup-init"
    missing_needed=0
  fi
elif [ "${#to_brew[@]}" -gt 0 ]; then
  info "install: brew install ${to_brew[*]}"
fi

echo
if [ "$missing_needed" = 0 ]; then ok "ready"; else warn "install the missing tools above"; exit 1; fi
