# shellcheck shell=bash disable=SC2154 # the variables are e2e.sh's
# e2e's helpers, sourced by scripts/commands/e2e.sh: waiting, failing with the logs, Core and the
# machine, and reading sessions. They use its variables ($T, $A, $url, …) when called.

fail() {
  miss "$*"
  for log in core machine; do [ -f "$T/$log.log" ] && { hint "--- $log.log (last 30 lines)"; tail -30 "$T/$log.log"; }; done
  exit 1
}
# done_with <pid>: waits up to 30 s for a command to end, then stops it.
done_with() {
  until_ 30 bash -c "! kill -0 $1" || kill "$1" 2>/dev/null
  wait "$1" 2>/dev/null || true
}

cleanup() {
  # shellcheck disable=SC2086 # unset pids drop out
  kill $term_pids $run_pid $second_pid $machine_pid $core_pid $repo_pid $writer_pid 2>/dev/null; wait 2>/dev/null
  [ -n "$sshd" ] && docker rm -f "$sshd" >/dev/null 2>&1
  docker exec ainkrad-pg dropdb --if-exists -U postgres "$db" >/dev/null 2>&1
  rm -rf "$T"
}
# Core's settings for this run: its own database, port and backups folder (no daily backup), and
# the Brain's stand-in model, so nothing is downloaded.
core_env() {
  env DATABASE_URL="postgres://postgres@127.0.0.1/$db" SERVER_PORT="$port" APP_URL="$url" \
    BACKUP_PATH="$T/backups" BACKUP_HOUR=99 BRAIN_MODEL=words "$@"
}
start_core() {
  # One subshell that becomes Core, so $! is Core itself and kill -9 reaches it.
  (cd apps/core && exec env DATABASE_URL="postgres://postgres@127.0.0.1/$db" SERVER_PORT="$port" APP_URL="$url" \
    BACKUP_PATH="$T/backups" BACKUP_HOUR=99 BRAIN_MODEL=words "$core_bin") \
    >> "$T/core.log" 2>&1 & core_pid=$!
  until_ 60 curl -sf "$url/api/health" || fail "Core didn't start"
}
# py <expression>: evaluates it with `d` = the JSON on stdin, and prints it.
py() { python3 -c "import json, sys; d = json.load(sys.stdin); print($1)"; }
online() { [ "$("$A" machines --json | py 'any(m["name"] == "e2e-machine" and m["online"] for m in d)')" = True ]; }
# Online, and no agent shown as "Checking…" (a machine links before it checks its agents). On a
# restart Core shows what it knew meanwhile, so this waits only for agents it never knew.
# Online, with the agents the run uses checked. Codex and OpenCode, from the default config, are never used here: their
# check (an npx download on a fresh server) can take minutes and the machine checks agents one by one.
checked() {
  [ "$("$A" machines --json | py 'any(m["name"] == "e2e-machine" and m["online"] and all(a.get("error") != "Checking…" for a in m.get("agents") or [] if a["id"] not in ("codex", "opencode")) for m in d)')" = True ]
}
start_machine() {
  "$A" machine run >> "$T/machine.log" 2>&1 & machine_pid=$!
  until_ 60 checked || fail "the machine didn't come online with its agents checked"
}
session() { "$A" api GET "/sessions/$1"; }
state_is() { [ "$(session "$1" | py 'd["state"]')" = "$2" ]; }
asking() { [ "$(session "$1" | py '(d.get("pending_ask") or {}).get("tool_call", {}).get("title")')" = "$2" ]; }
