#!/usr/bin/env bash
# The M1 acceptance list, end to end: a throwaway Core, CLI and machine (the fake agent as
# `claude`) on a local repo served over HTTP. Exits non-zero at the first mismatch.
#
#   ak e2e
#
# Needs Docker for Postgres (`ak db`); everything else is built here and removed afterwards.
# shellcheck source=../lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
[[ "${1:-}" =~ ^(-h|--help|help)$ ]] && { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
cd "$ROOT" || exit 1

free_port() { python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
# until_ <seconds> <command…>: retries the command every half second until it succeeds.
until_() {
  local tries=$(($1 * 2)); shift
  for _ in $(seq 1 "$tries"); do "$@" >/dev/null 2>&1 && return 0; sleep 0.5; done
  return 1
}
fail() {
  miss "$*"
  for log in core machine; do [ -f "$T/$log.log" ] && { hint "--- $log.log (last 30 lines)"; tail -30 "$T/$log.log"; }; done
  exit 1
}
pass() { ok "$*"; }
# done_with <pid>: waits up to 30 s for a command to end, then stops it.
done_with() {
  until_ 30 bash -c "! kill -0 $1" || kill "$1" 2>/dev/null
  wait "$1" 2>/dev/null || true
}

step "Postgres"
"$ROOT/scripts/run.sh" db >/dev/null
sync_env apps/core; rust_ready apps/core; rust_ready apps/cli
step "build Core, ainkrad and the fake agent"
(cd apps/core && cargo build -q) || die "Core didn't build"
(cd config/rust && cargo build -q -p ainkrad-cli -p ainkrad-runner --bins) || die "ainkrad didn't build"
core_bin="$(cd apps/core && cargo metadata -q --format-version 1 --no-deps | sed -E 's/.*"target_directory":"([^"]+)".*/\1/')/debug/ainkrad-core"
A="$ROOT/config/rust/target/debug/ainkrad"
fake="$ROOT/config/rust/target/debug/fake-agent"
fixture="$ROOT/packages/rust/runner/tests/fixtures/claude.jsonl"

T="$(mktemp -d)"; db="ainkrad_e2e_$$"; port="$(free_port)"; repo_port="$(free_port)"
url="http://127.0.0.1:$port"
export AINKRAD_CLI_CONFIG="$T/cli.json" AINKRAD_MACHINE_DIR="$T/machine"
core_pid="" machine_pid="" repo_pid="" run_pid="" second_pid=""
cleanup() {
  # shellcheck disable=SC2086 # unset pids drop out
  kill $run_pid $second_pid $machine_pid $core_pid $repo_pid 2>/dev/null; wait 2>/dev/null
  docker exec ainkrad-pg dropdb --if-exists -U postgres "$db" >/dev/null 2>&1
  rm -rf "$T"
}
trap cleanup EXIT
core_env() { env DATABASE_URL="postgres://postgres@127.0.0.1/$db" SERVER_PORT="$port" APP_URL="$url" "$@"; }
start_core() {
  # One subshell that becomes Core, so $! is Core itself and kill -9 reaches it.
  (cd apps/core && exec env DATABASE_URL="postgres://postgres@127.0.0.1/$db" SERVER_PORT="$port" APP_URL="$url" "$core_bin") \
    >> "$T/core.log" 2>&1 & core_pid=$!
  until_ 60 curl -sf "$url/api/health" || fail "Core didn't start"
}
# py <expression>: evaluates it with `d` = the JSON on stdin, and prints it.
py() { python3 -c "import json, sys; d = json.load(sys.stdin); print($1)"; }
online() { [ "$("$A" machines --json | py 'any(m["name"] == "e2e-machine" and m["online"] for m in d)')" = True ]; }
start_machine() {
  "$A" machine run >> "$T/machine.log" 2>&1 & machine_pid=$!
  until_ 60 online || fail "the machine didn't come online"
}
session() { "$A" api GET "/sessions/$1"; }
state_is() { [ "$(session "$1" | py 'd["state"]')" = "$2" ]; }
asking() { [ "$(session "$1" | py '(d.get("pending_ask") or {}).get("tool_call", {}).get("title")')" = "$2" ]; }

step "1. Core on an empty database; ainkrad core pair prints a code"
docker exec ainkrad-pg createdb -U postgres "$db" || fail "couldn't create $db"
start_core
code="$(cd apps/core && core_env "$core_bin" pair 2>/dev/null | head -1)"
[[ "$code" =~ ^[0-9A-Z]{4}-[0-9A-Z]{4}$ ]] || fail "core pair printed '$code'"
pass "code $code"

step "2. ainkrad connect"
"$A" connect "$url" --code "$code" --name e2e-laptop >/dev/null || fail "connect failed"
pass "connected"

step "3. machine add → machine join (the fake agent as claude)"
machine_code="$("$A" machine add | grep -oE '[0-9A-Z]{4}-[0-9A-Z]{4}' | head -1)"
"$A" machine join "$url" --code "$machine_code" --name e2e-machine --no-service >/dev/null || fail "join failed"
config="$AINKRAD_MACHINE_DIR/config.toml"
awk -v cmd="command = [\"$fake\", \"$fixture\", \"5\"]" \
  '/^\[agents\.claude\]$/ { c = 1 } c && /^command = / { print cmd; c = 0; next } { print }' "$config" > "$config.new" \
  && mv "$config.new" "$config"
grep -q "$fake" "$config" || fail "couldn't set the fake agent in $config"
start_machine
pass "e2e-machine online"

step "4. project add demo --repo <local bare repo>"
mkdir -p "$T/srv" "$T/seed"
git init -q --bare -b main "$T/srv/demo.git"
git -C "$T/seed" init -q -b main
printf '# demo\n' > "$T/seed/README.md"
git -C "$T/seed" add README.md
git -C "$T/seed" -c user.name=e2e -c user.email=e2e@example.com commit -q -m "Start"
git -C "$T/seed" push -q "$T/srv/demo.git" main
git --git-dir="$T/srv/demo.git" update-server-info
(cd "$T/srv" && exec python3 -m http.server "$repo_port" --bind 127.0.0.1 >/dev/null 2>&1) & repo_pid=$!
until_ 20 curl -sf "http://127.0.0.1:$repo_port/demo.git/HEAD" || fail "the repo server didn't start"
"$A" project add demo --repo "http://127.0.0.1:$repo_port/demo.git" >/dev/null || fail "project add failed"
pass "demo on http://127.0.0.1:$repo_port/demo.git"

step "4b. two machines online: run without -m says how to pick one"
second_code="$("$A" machine add | grep -oE '[0-9A-Z]{4}-[0-9A-Z]{4}' | head -1)"
AINKRAD_MACHINE_DIR="$T/machine2" "$A" machine join "$url" --code "$second_code" --name e2e-second --no-service >/dev/null \
  || fail "the second join failed"
AINKRAD_MACHINE_DIR="$T/machine2" "$A" machine run >> "$T/machine2.log" 2>&1 & second_pid=$!
until_ 60 bash -c "\"$A\" machines --json | grep -c '\"online\": *true' | grep -q 2" || fail "the second machine didn't come online"
"$A" run -p demo "hello" < /dev/null > "$T/pick.out" 2>&1 && fail "run picked a machine by itself"
if ! grep -q "Pick one with -m: .*e2e-machine" "$T/pick.out" || ! grep -q "e2e-second" "$T/pick.out"; then
  fail "no hint to pick a machine: $(cat "$T/pick.out")"
fi
kill "$second_pid"; wait "$second_pid" 2>/dev/null; second_pid=""
"$A" machine remove e2e-second >/dev/null || fail "couldn't remove the second machine"
pass "run asks to pick with -m"

step "5. run shows the steps and an ask"
"$A" run -p demo "make a change" < /dev/null > "$T/run.out" 2>&1 & run_pid=$!
until_ 60 grep -q "Answer with" "$T/run.out" || fail "no ask: $(cat "$T/run.out")"
id="$(grep -oE 'ses_[0-9A-Z]+' "$T/run.out" | head -1)"
grep -q "✓ Read README.md" "$T/run.out" || fail "no step rows: $(cat "$T/run.out")"
grep -q "? Write notes.txt?" "$T/run.out" || fail "no ask line: $(cat "$T/run.out")"
pass "$id asks to write notes.txt"

step "7. kill and restart Core while it asks"
kill -9 "$core_pid"; wait "$core_pid" 2>/dev/null || true
done_with "$run_pid"; run_pid=""
start_core
until_ 60 online || fail "the machine didn't come back after Core restarted"
pass "Core restarted, the machine is back"

step "6. answer allow → the turn ends; diff prints the files"
# The machine re-sends the open question after it reconnects: answering before that is refused.
until_ 60 asking "$id" "Write notes.txt" || fail "the question didn't come back after the restart: $(session "$id")"
"$A" answer "$id" allow >/dev/null || fail "answer failed"
until_ 60 asking "$id" "Edit README.md" || fail "no second ask: $(session "$id")"
"$A" answer "$id" allow >/dev/null || fail "the second answer failed"
until_ 60 state_is "$id" waiting || fail "the turn didn't end: $(session "$id")"
"$A" follow "$id" < /dev/null > "$T/follow.out" 2>&1 || fail "follow failed: $(cat "$T/follow.out")"
grep -q "■ Done" "$T/follow.out" || fail "follow shows no end: $(cat "$T/follow.out")"
"$A" diff "$id" > "$T/diff.out" || fail "diff failed"
if ! grep -q "+These are my notes." "$T/diff.out" || ! grep -q "+Hello!" "$T/diff.out"; then
  fail "diff lacks the edits: $(cat "$T/diff.out")"
fi
pass "notes.txt and README.md in the diff"

step "7. nothing lost or duplicated (seq check)"
"$A" api GET "/sessions/$id/updates?limit=500" > "$T/updates.json"
seqs="$(python3 -c '
import json, sys
rows = json.load(open(sys.argv[1]))["updates"]
seqs = [r["seq"] for r in rows]
assert seqs == list(range(1, len(seqs) + 1)), f"seqs are not 1..n: {seqs}"
ends = [r for r in rows if r["kind"] == "turn_end"]
assert len(ends) == 1 and rows[-1]["kind"] == "turn_end", "not exactly one turn_end, last"
print(len(seqs))' "$T/updates.json")" || fail "the history is wrong"
pass "$seqs rows, 1..$seqs, one turn_end"

step "8. kill the machine during a turn → interrupted; say resumes it"
"$A" run -p demo "make another change" < /dev/null > "$T/run2.out" 2>&1 & run_pid=$!
until_ 60 grep -q "Answer with" "$T/run2.out" || fail "no ask: $(cat "$T/run2.out")"
id2="$(grep -oE 'ses_[0-9A-Z]+' "$T/run2.out" | head -1)"
kill -9 "$machine_pid"; wait "$machine_pid" 2>/dev/null || true
start_machine
until_ 60 state_is "$id2" interrupted || fail "not interrupted: $(session "$id2")"
done_with "$run_pid"; run_pid=""
"$A" say "$id2" "continue" < /dev/null > "$T/say.out" 2>&1 || fail "say failed: $(cat "$T/say.out")"
grep -q "Your turn" "$T/say.out" || fail "say didn't finish the turn: $(cat "$T/say.out")"
pass "$id2 interrupted, then resumed"

ok "e2e passed"
