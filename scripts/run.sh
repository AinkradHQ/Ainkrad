#!/usr/bin/env bash
# Ainkrad — the one entry point for working in this repository.
# Run it with no arguments for help.
# shellcheck source=lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

help() {
  cat <<EOF
${BOLD}Ainkrad${RESET} — ak <command> [args]

${BOLD}Get started${RESET}
  setup                      check this computer is ready and fix what is missing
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
  env [part]                 write each app's .env from the root .env (run before every part command)
  db                         start the dev Postgres (Docker, 127.0.0.1:5432, database 'ainkrad')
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
  [ -n "$hit" ] || die "no part named '$1' — see: ak list"
  [ "$(echo "$hit" | wc -l)" -eq 1 ] || die "'$1' matches several parts — use its path: $(echo "$hit" | tr '\n' ' ')"
  echo "$hit"
}

# task <target> [part]: runs a Makefile target in one part, or in every part
task() {
  local target="$1" dirs d
  if [ -n "${2:-}" ]; then dirs="$(resolve "$2")"; else dirs="$(parts)"; fi
  [ -n "$dirs" ] || { info "no parts yet — add one with: ak new"; return; }
  for d in $dirs; do step "$target $d"; sync_env "$d"; make -C "$ROOT/$d" --no-print-directory "$target"; done
}

list() {
  local p
  [ -n "$(parts)" ] || { info "no parts yet — add one with: ak new"; return; }
  printf "${BOLD}%-28s %s${RESET}\n" PART KIND
  for p in $(parts); do printf '%-28s %s\n' "$p" "$(kind_of "$p")"; done
}

cmd="${1:-help}"; shift || true
# setup prints its own banner (with the machine); ci-matrix is machine output.
case "$cmd" in
  setup|ci-matrix) ;;
  *) branch="$(git -C "$ROOT" branch --show-current 2>/dev/null || true)"
     banner "$cmd${*:+ $*}${branch:+  ·  $branch}" ;;
esac
case "$cmd" in
  help|-h|--help)          help ;;
  setup|new|check|ci-matrix) exec "$ROOT/scripts/commands/$cmd.sh" "$@" ;;
  list)                    list ;;
  env)
    if [ -n "${1:-}" ]; then dirs="$(resolve "$1")"; else dirs="$(parts)"; fi
    for d in $dirs; do
      [ -f "$ROOT/$d/.env.example" ] || continue
      sync_env "$d" && ok "$d/.env"
    done ;;
  db)
    require docker "install Docker Desktop"
    docker start ainkrad-pg >/dev/null 2>&1 || docker run -d --name ainkrad-pg --restart unless-stopped \
      -p 127.0.0.1:5432:5432 -v ainkrad-pg:/var/lib/postgresql/data -e POSTGRES_HOST_AUTH_METHOD=trust postgres:17 >/dev/null
    until docker exec ainkrad-pg pg_isready -q -U postgres; do sleep 1; done
    docker exec ainkrad-pg psql -U postgres -tAc "select 1 from pg_database where datname = 'ainkrad'" | grep -q 1 \
      || docker exec ainkrad-pg createdb -U postgres ainkrad
    ok "Postgres is up: postgres://postgres@127.0.0.1/ainkrad" ;;
  dev)
    part="${1:-}"
    if [ -z "$part" ]; then
      is_tty || die "usage: ak dev <part>"
      apps="$(parts | grep '^apps/' || true)"
      [ -n "$apps" ] || die "no apps yet — add one with: ak new"
      # shellcheck disable=SC2086 # one option per app
      part="$(choose "Which app" $apps)"
    fi
    part="$(resolve "$part")"; sync_env "$part"
    make -C "$ROOT/$part" --no-print-directory dev ;;
  build|test|lint|fmt|clean)
    [[ "${1:-}" =~ ^(-h|--help)$ ]] && { echo "usage: ak $cmd [part]"; exit 0; }
    task "$cmd" "${1:-}" ;;
  *) help; echo; die "unknown command '$cmd'" ;;
esac
