#!/usr/bin/env bash
# Ainkrad — the one entry point for working in this repository.
# Run it with no arguments for help.
# shellcheck source=lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

help() {
  local apps
  apps="$(parts | grep '^apps/' | sed 's|apps/||' || true)"
  cat <<EOF
${BOLD}Usage${RESET}  ak <command> [part] [args]          run it from any folder in the repo

${BOLD}First time${RESET}
  ./ak setup                 check this computer, fix what is missing, put ak on your PATH

${BOLD}Run${RESET}
  dev [app]                  run an app (Core: http://127.0.0.1:7420); with none, Core and a
                             machine paired to it (its state in .dev/machine)
  <app> [command]            run an app's own command; without one, list them
  db                         start the dev Postgres (Docker, 127.0.0.1:5432, database ainkrad)

${BOLD}Check and build${RESET}  — leave out the part to run on every part
  test  [part] [filter]      run the tests; filter: a test file or part of a test's name
  lint  [part]               check formatting and lints (what CI runs)
  fmt   [part]               format the code
  build [part]               build
  clean [part]               delete build output

${BOLD}Project${RESET}
  setup [--check]            check this computer is ready and fix what is missing
  list                       every part and its kind
  new [kind] [name]          add an app or a shared package (guided without arguments)
  env [part]                 write each app's .env from the root .env (every command does it too)
  check                      the dependency rule: apps use packages, never each other
  e2e                        the M1 acceptance list against a throwaway Core and machine
  e2e-install                Core's install, update and restore on a throwaway Linux server (Docker)
  release-notes <tag>        a release's description: what's new, how to get it (--changes: the list only)
  help                       this screen (also -h, --help)

${BOLD}Core on a server${RESET}
  core deploy <ssh-host>     build the last commit for Linux here, then install or update it there
  core package [arch]        only build that package (arm64 or x64)

${BOLD}Examples${RESET}
  ak dev                     start Core and a machine for it
  ak dev core                start Core
  ak core migrate            create Core's tables
  ak core route:list         list Core's routes
  ak test core               test one part
  ak test core e2e           run one test file (apps/core/tests/e2e.rs)
  ak lint                    lint every part
  ak core deploy my-server --domain core.example.com
                             put Core on a server (without --domain: update it)
  ak mac release             build the Mac app's fast Release copy and open it

EOF
  printf '%sApps: %s. Parts are named like core or protocol, or by path (packages/rust/redact).\n' "$DIM" \
    "$(echo "$apps" | paste -sd ',' - | sed 's/,/, /g')"
  printf 'Most commands take --help.%s\n' "$RESET"
}

# app_command <dir> [args]: an app's own command line, run in its folder.
app_command() {
  local dir="$1"; shift
  # A command the repo adds to an app, like `ak core deploy`: scripts/commands/core-deploy.sh.
  local own="$ROOT/scripts/commands/${dir#apps/}-${1:-}.sh"
  [ -n "${1:-}" ] && [ -x "$own" ] && exec "$own" "${@:2}"
  sync_env "$dir"
  case "$(kind_of "$dir")" in
    laravel) [ $# -gt 0 ] || set -- list
             (cd "$ROOT/$dir" && cargo run -q -- "$@") ;;
    rust)    (cd "$ROOT/$dir" && cargo run -q -- "$@") ;;
    swift)   swift_command "$dir" "$@" ;;
    *)       die "$dir has no command line of its own; try: ak dev ${dir#apps/}" ;;
  esac
}

# swift_command <dir> [command]: a Swift app's own commands (Makefile targets beyond the usual ones).
swift_command() {
  local dir="$1" name="${1#apps/}" cmd="${2:-help}"
  case "$cmd" in
    release) make -C "$ROOT/$dir" --no-print-directory release ;;
    -h|--help|help)
      printf '%sCommands of %s%s\n' "$BOLD" "$name" "$RESET"
      printf '  release    build an optimised Release copy into %s/build/release and open it: the fast build\n' "$dir"
      printf '             for daily use. Same bundle id, signing and Keychain as ak dev %s, so pairing keeps\n' "$name"
      printf '             working. It refuses while a copy at another path runs (the dev copy): quit that first.\n' ;;
    *) die "$name has no command '$cmd'; see: ak $name help" ;;
  esac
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

# task <target> [part] [filter]: runs a Makefile target in one part, or in every part. A filter
# (test only) reaches the Makefile as FILTER.
task() {
  local target="$1" dirs d vars=()
  if [ -n "${2:-}" ]; then dirs="$(resolve "$2")"; else dirs="$(parts)"; fi
  [ -n "${3:-}" ] && vars=("FILTER=$3")
  [ -n "$dirs" ] || { info "no parts yet — add one with: ak new"; return; }
  for d in $dirs; do step "$target $d"; sync_env "$d"; rust_ready "$d"; make -C "$ROOT/$d" --no-print-directory "$target" ${vars[@]+"${vars[@]}"}; done
}

# dev_all: Core (or the one already answering) and a machine paired to it, until Ctrl-C. The
# machine is joined once, with --no-service: an installed machine service is never touched.
dev_all() {
  local dev="$ROOT/.dev" port url core_dir cli core_pid="" machine_pid="" code
  export AINKRAD_MACHINE_DIR="$dev/machine"
  sync_env apps/core; rust_ready apps/core; rust_ready apps/cli
  # Core lets the environment override .env; so does this.
  port="${SERVER_PORT:-$(grep '^SERVER_PORT=' "$ROOT/apps/core/.env" | tail -1 | cut -d= -f2-)}"
  url="http://127.0.0.1:${port:-7420}"
  step "build Core and ainkrad"
  (cd "$ROOT/apps/core" && cargo build -q) || die "Core didn't build"
  (cd "$ROOT/apps/cli" && cargo build -q) || die "ainkrad didn't build"
  core_dir="$(cd "$ROOT/apps/core" && cargo metadata -q --format-version 1 --no-deps | sed -E 's/.*"target_directory":"([^"]+)".*/\1/')"
  cli="$ROOT/config/rust/target/debug/ainkrad"
  mkdir -p "$dev"
  trap 'kill $machine_pid $core_pid 2>/dev/null; wait 2>/dev/null' EXIT
  trap 'exit 0' INT TERM
  if curl -sf "$url/api/health" >/dev/null; then
    info "Core already runs at $url: using it"
  else
    step "start Core at $url"
    (cd "$ROOT/apps/core" && exec "$core_dir/debug/ainkrad-core") & core_pid=$!
    for _ in $(seq 1 120); do curl -sf "$url/api/health" >/dev/null && break; sleep 0.5; done
    curl -sf "$url/api/health" >/dev/null || die "Core didn't start at $url"
  fi
  # No pairing yet, or one this Core no longer accepts (its database was reset): pair, replacing a dead one.
  local creds="$AINKRAD_MACHINE_DIR/credentials.json" token=""
  [ -f "$creds" ] && token="$(sed -n 's/.*"token" *: *"\([^"]*\)".*/\1/p' "$creds")"
  if [ -z "$token" ] || [ "$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $token" "$url/api/me")" = 401 ]; then
    step "pair a machine"
    code="$(cd "$ROOT/apps/core" && "$core_dir/debug/ainkrad-core" pair --runner | head -1)"
    "$cli" machine join "$url" --code "$code" --name "$(hostname -s)-dev" --no-service
  fi
  step "run the machine (its log: .dev/machine.log; its settings: .dev/machine/config.toml)"
  "$cli" machine run >> "$dev/machine.log" 2>&1 & machine_pid=$!
  ok "ready — try: ak cli machines   ·   Ctrl-C stops Core and the machine"
  # Core in the foreground when we started it; otherwise the machine.
  wait "${core_pid:-$machine_pid}"
}

list() {
  local p
  [ -n "$(parts)" ] || { info "no parts yet — add one with: ak new"; return; }
  printf "${BOLD}%-28s %s${RESET}\n" PART KIND
  for p in $(parts); do printf '%-28s %s\n' "$p" "$(kind_of "$p")"; done
}

cmd="${1:-help}"; shift || true
case "$cmd" in -h|--help) cmd=help ;; esac
# setup prints its own banner (with the machine); ci-matrix is machine output.
case "$cmd" in
  setup|ci-matrix|release-notes) ;;
  *) branch="$(git -C "$ROOT" branch --show-current 2>/dev/null || true)"
     banner "$cmd${*:+ $*}${branch:+  ·  $branch}" ;;
esac
case "$cmd" in
  help|-h|--help)          help ;;
  setup|new|check|ci-matrix|e2e|e2e-install|release-notes) exec "$ROOT/scripts/commands/$cmd.sh" "$@" ;;
  list)                    list ;;
  env)
    if [ -n "${1:-}" ]; then dirs="$(resolve "$1")"; else dirs="$(parts)"; fi
    for d in $dirs; do
      [ -f "$ROOT/$d/.env.example" ] || continue
      sync_env "$d" && ok "$d/.env"
    done ;;
  db)
    require docker "install Docker Desktop"
    # postgres:17 with the pgvector extension, which the Brain searches by meaning with.
    image=pgvector/pgvector:pg17-trixie
    # A container made before that runs plain postgres:17: made again on the same volume, which keeps its data.
    if [ "$(docker inspect -f '{{.Config.Image}}' ainkrad-pg 2>/dev/null || echo "$image")" != "$image" ]; then
      docker rm -f ainkrad-pg >/dev/null
    fi
    docker start ainkrad-pg >/dev/null 2>&1 || docker run -d --name ainkrad-pg --restart unless-stopped \
      -p 127.0.0.1:5432:5432 -v ainkrad-pg:/var/lib/postgresql/data -e POSTGRES_HOST_AUTH_METHOD=trust "$image" >/dev/null
    until docker exec ainkrad-pg pg_isready -q -U postgres; do sleep 1; done
    docker exec ainkrad-pg psql -U postgres -tAc "select 1 from pg_database where datname = 'ainkrad'" | grep -q 1 \
      || docker exec ainkrad-pg createdb -U postgres ainkrad
    ok "Postgres is up: postgres://postgres@127.0.0.1/ainkrad" ;;
  dev)
    [[ "${1:-}" =~ ^(-h|--help)$ ]] && { echo "usage: ak dev [app]   with no app: Core and a machine paired to it"; exit 0; }
    [ -n "${1:-}" ] || { dev_all; exit; }
    part="$(resolve "$1")"; sync_env "$part"; rust_ready "$part"
    make -C "$ROOT/$part" --no-print-directory dev ;;
  test)
    [[ "${1:-}" =~ ^(-h|--help)$ ]] && { echo "usage: ak test [part] [filter]   filter: a test file (tests/<filter>.rs) or part of a test's name"; exit 0; }
    if [ -n "${2:-}" ] && [[ ! "$2" =~ ^[A-Za-z0-9_:-]+$ ]]; then die "a filter is letters, digits, _, : and -"; fi
    task test "${1:-}" "${2:-}" ;;
  build|lint|fmt|clean)
    [[ "${1:-}" =~ ^(-h|--help)$ ]] && { echo "usage: ak $cmd [part]"; exit 0; }
    task "$cmd" "${1:-}" ;;
  *)
    if [ ! -f "$ROOT/apps/$cmd/Makefile" ]; then
      parts | grep -qE "/$cmd$" && die "$cmd is a package, with no commands of its own; try: ak test $cmd"
      help; echo; die "unknown command '$cmd'"
    fi
    app_command "apps/$cmd" "$@" ;;
esac
