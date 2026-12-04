#!/usr/bin/env bash
# Ainkrad — the one entry point for working in this repository.
# Run it with no arguments for help.
# shellcheck source=lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

help() {
  cat <<EOF
${BOLD}Ainkrad${RESET} — scripts/run.sh <command> [args]

${BOLD}Get started${RESET}
  setup                      check your tools, offer to install missing ones
  new [kind] [name]          add an app or shared package (guided when args are left out)
  list                       show every part and its kind

${BOLD}Work on parts${RESET}  — leave out <part> to run on every part
  dev   <part>               run an app
  build [part]               build
  test  [part]               run tests
  lint  [part]               check formatting and lints
  fmt   [part]               format the code
  clean [part]               remove build output

${BOLD}Repository${RESET}
  check                      enforce the rule: apps use packages, never each other
  ci-matrix [base-sha]       the parts CI checks (used by the workflow)

${DIM}<part> is a name like 'runner' or 'proto', or a path like apps/runner.
Every command takes --help.${RESET}
EOF
}

# resolve <part> -> its folder, by name or path
resolve() {
  local p="${1%/}" hit
  [ -f "$ROOT/$p/Makefile" ] && { echo "$p"; return; }
  hit="$(parts | grep -E "(^|/)$p$" || true)"
  [ -n "$hit" ] || die "no part named '$1' — see: scripts/run.sh list"
  [ "$(echo "$hit" | wc -l)" -eq 1 ] || die "'$1' matches several parts — use its path: $(echo "$hit" | tr '\n' ' ')"
  echo "$hit"
}

# task <target> [part]: runs a Makefile target in one part, or in every part
task() {
  local target="$1" dirs d
  if [ -n "${2:-}" ]; then dirs="$(resolve "$2")"; else dirs="$(parts)"; fi
  [ -n "$dirs" ] || { info "no parts yet — add one with: scripts/run.sh new"; return; }
  for d in $dirs; do step "$target $d"; make -C "$ROOT/$d" --no-print-directory "$target"; done
}

list() {
  local p
  [ -n "$(parts)" ] || { info "no parts yet — add one with: scripts/run.sh new"; return; }
  printf "${BOLD}%-28s %s${RESET}\n" PART KIND
  for p in $(parts); do printf '%-28s %s\n' "$p" "$(kind_of "$p")"; done
}

cmd="${1:-help}"; shift || true
case "$cmd" in
  help|-h|--help)          help ;;
  setup|new|check|ci-matrix) exec "$ROOT/scripts/commands/$cmd.sh" "$@" ;;
  list)                    list ;;
  dev)
    part="${1:-}"
    if [ -z "$part" ]; then
      is_tty || die "usage: scripts/run.sh dev <part>"
      apps="$(parts | grep '^apps/' || true)"
      [ -n "$apps" ] || die "no apps yet — add one with: scripts/run.sh new"
      # shellcheck disable=SC2086 # one option per app
      part="$(choose "Which app" $apps)"
    fi
    make -C "$ROOT/$(resolve "$part")" --no-print-directory dev ;;
  build|test|lint|fmt|clean)
    [[ "${1:-}" =~ ^(-h|--help)$ ]] && { echo "usage: scripts/run.sh $cmd [part]"; exit 0; }
    task "$cmd" "${1:-}" ;;
  *) help; echo; die "unknown command '$cmd'" ;;
esac
