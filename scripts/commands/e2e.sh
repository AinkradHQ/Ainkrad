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
core_pid="" machine_pid="" repo_pid="" run_pid="" second_pid="" term_pids="" sshd=""
cleanup() {
  # shellcheck disable=SC2086 # unset pids drop out
  kill $term_pids $run_pid $second_pid $machine_pid $core_pid $repo_pid 2>/dev/null; wait 2>/dev/null
  [ -n "$sshd" ] && docker rm -f "$sshd" >/dev/null 2>&1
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

step "9. a project on two repos: one session changes both, two branches, both pushed"
# Two bare repos, api and web, each with its README.
for name in api web; do
  git init -q --bare -b main "$T/srv/$name.git"
  rm -rf "$T/seed" && mkdir -p "$T/seed" && git -C "$T/seed" init -q -b main
  printf '# demo\n' > "$T/seed/README.md"
  git -C "$T/seed" add README.md
  git -C "$T/seed" -c user.name=e2e -c user.email=e2e@example.com commit -q -m "Start"
  git -C "$T/seed" push -q "$T/srv/$name.git" main
  git --git-dir="$T/srv/$name.git" update-server-info
done
"$A" project add duo --repo "http://127.0.0.1:$repo_port/api.git" --repo "http://127.0.0.1:$repo_port/web.git" >/dev/null \
  || fail "the two-repo project add failed"
# The same recording as `duo`, with notes.txt written in api and README.md edited in web.
sed -e 's|/work/demo/notes.txt|/work/demo/api/notes.txt|g' -e 's|/work/demo/README.md|/work/demo/web/README.md|g' \
  "$fixture" > "$T/duo.jsonl"
printf '\n[agents.duo]\nname = "Duo"\ncommand = ["%s", "%s", "5"]\n' "$fake" "$T/duo.jsonl" >> "$config"
kill "$machine_pid"; wait "$machine_pid" 2>/dev/null || true
start_machine
"$A" run -p duo -a duo "change both repos" < /dev/null > "$T/run3.out" 2>&1 & run_pid=$!
until_ 60 grep -q "Answer with" "$T/run3.out" || fail "no ask: $(cat "$T/run3.out")"
id3="$(grep -oE 'ses_[0-9A-Z]+' "$T/run3.out" | head -1)"
done_with "$run_pid"; run_pid=""
"$A" answer "$id3" allow >/dev/null || fail "answer failed"
until_ 60 asking "$id3" "Edit README.md" || fail "no second ask: $(session "$id3")"
"$A" answer "$id3" allow >/dev/null || fail "the second answer failed"
until_ 60 state_is "$id3" waiting || fail "the turn didn't end: $(session "$id3")"
files="$("$A" api GET "/sessions/$id3/diff" | py 'sorted("%s/%s" % (f.get("repo"), f["path"]) for f in d["files"])')"
[ "$files" = "['api/notes.txt', 'web/README.md']" ] || fail "the diff isn't per repo: $files"
"$A" api POST "/sessions/$id3/pr" '{}' > "$T/norepo.out" 2>&1 && fail "a push without a repo went through"
grep -q "Pick which of the session's repos this is for." "$T/norepo.out" || fail "no repo sentence: $(cat "$T/norepo.out")"
for pair in api:feat/api-notes web:feat/web-readme; do
  repo="${pair%%:*}" branch="${pair#*:}"
  "$A" api POST "/sessions/$id3/branch" "{\"repo\":\"$repo\",\"name\":\"$branch\"}" >/dev/null || fail "couldn't name $branch in $repo"
  # The served repos are read-only over HTTP: pushes go to the bare repo on disk.
  git -C "$AINKRAD_MACHINE_DIR/work/$id3/$repo" config remote.origin.pushurl "$T/srv/$repo.git"
  # The push lands; the pull request can't open on a repo that isn't on GitHub.
  "$A" api POST "/sessions/$id3/pr" "{\"repo\":\"$repo\"}" > "$T/pr.out" 2>&1 && fail "a pull request opened off GitHub"
  grep -q "Pull requests work for GitHub repos only." "$T/pr.out" || fail "the push in $repo said: $(cat "$T/pr.out")"
  git --git-dir="$T/srv/$repo.git" rev-parse -q --verify "refs/heads/$branch" >/dev/null || fail "$branch wasn't pushed to $repo"
done
git --git-dir="$T/srv/api.git" show "feat/api-notes:notes.txt" | grep -q "These are my notes." || fail "api's push lacks notes.txt"
git --git-dir="$T/srv/web.git" show "feat/web-readme:README.md" | grep -q "Hello!" || fail "web's push lacks the README edit"
"$A" follow "$id3" < /dev/null > "$T/follow3.out" 2>&1 || fail "follow failed: $(cat "$T/follow3.out")"
grep -q "branches api: feat/api-notes · web: feat/web-readme" "$T/follow3.out" || fail "follow shows no branch per repo: $(head -3 "$T/follow3.out")"
pass "$id3 changed api and web; feat/api-notes and feat/web-readme pushed"

step "10. terminals: open → echo → resize → reattach replay → exit → no processes left"
# /bin/sh, so the prompts and replies are the same on every computer.
kill "$machine_pid"; wait "$machine_pid" 2>/dev/null || true
export SHELL=/bin/sh
start_machine
# terminal <id> <field>: one field of a terminal, None when it has none.
terminal() { "$A" terminals --all --json | py "[t for t in d if t['id'] == '$1'][0].get('$2')"; }
ended_as() { [ "$(terminal "$1" reason)" = "$2" ]; }
mkfifo "$T/one.in" "$T/two.in"
"$A" terminal open -m e2e-machine --size 80x24 < "$T/one.in" > "$T/one.out" 2> "$T/one.err" & term_pids="$!"
exec 3> "$T/one.in"
until_ 30 grep -qE 'trm_[0-9A-Z]+' "$T/one.err" || fail "terminal open printed: $(cat "$T/one.err")"
tid="$(grep -oE 'trm_[0-9A-Z]+' "$T/one.err" | head -1)"
printf "printf 'e2e:%%s:%%s\\n' hello \$\$\n" >&3
until_ 30 grep -qE 'e2e:hello:[0-9]+' "$T/one.out" || fail "no echo: $(cat "$T/one.out")"
shell_pid="$(grep -oE 'e2e:hello:[0-9]+' "$T/one.out" | head -1 | cut -d: -f3)"
[ "$(terminal "$tid" state)" = running ] || fail "not running: $("$A" terminals --all --json)"
pass "$tid echoes (its shell is pid $shell_pid)"

# A second attach replays the ring; once it types, its size is the one in use.
"$A" terminal attach "$tid" --size 100x30 < "$T/two.in" > "$T/two.out" 2> "$T/two.err" & term_pids="$term_pids $!"
exec 4> "$T/two.in"
until_ 30 grep -q 'e2e:hello' "$T/two.out" || fail "the reattach didn't replay: $(cat "$T/two.out")"
printf 'stty size\n' >&4
until_ 30 grep -q '30 100' "$T/two.out" || fail "not resized: $(cat "$T/two.out")"
until_ 30 grep -q '30 100' "$T/one.out" || fail "the first screen didn't see the resize: $(cat "$T/one.out")"
pass "replayed on reattach; resized to 100x30"

printf 'exit 3\n' >&4
exec 3>&- 4>&-
for pid in $term_pids; do done_with "$pid"; done; term_pids=""
grep -q "exit code 3" "$T/one.err" || fail "open didn't say how it ended: $(cat "$T/one.err")"
[ "$(terminal "$tid" exit_code)" = 3 ] || fail "not ended with 3: $("$A" terminals --all --json)"
kill -0 "$shell_pid" 2>/dev/null && fail "the shell $shell_pid is still running"
pass "$tid ended with exit code 3; its shell is gone"

# A machine that stops takes its terminals with it, and they end as machine_restarted.
"$A" terminal open -m e2e-machine < "$T/one.in" > "$T/three.out" 2> "$T/three.err" & term_pids="$!"
exec 3> "$T/one.in"
until_ 30 grep -qE 'trm_[0-9A-Z]+' "$T/three.err" || fail "terminal open printed: $(cat "$T/three.err")"
tid2="$(grep -oE 'trm_[0-9A-Z]+' "$T/three.err" | head -1)"
printf 'sleep 4243 & nohup sleep 4244 >/dev/null 2>&1 & sleep 4242\n' >&3
# The [p] keeps pgrep from matching its own command line.
until_ 30 pgrep -f "slee[p] 4242" || fail "sleep didn't start in $tid2"
kill "$machine_pid"; wait "$machine_pid" 2>/dev/null || true
until_ 10 bash -c '! pgrep -f "slee[p] 424[234]"' || fail "the machine left a sleep running: $(pgrep -fl 'slee[p] 424')"
exec 3>&-
start_machine
until_ 30 ended_as "$tid2" machine_restarted || fail "not ended as machine_restarted: $("$A" terminals --all --json)"
done_with "$term_pids"; term_pids=""
"$A" terminal end "$tid" >/dev/null || fail "couldn't remove $tid"
pass "the machine's stop killed $tid2, which ended as machine_restarted"

step "11. hosts: a key Core made logs ssh in to a real sshd, with a forward, then through a jump host"
# banner <port>: an SSH server answers there.
banner() { python3 -c 'import socket, sys; s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), 2); s.settimeout(2); sys.exit(s.recv(7) != b"SSH-2.0")' "$1"; }
key_id="$("$A" api POST /ssh-keys '{"name":"e2e"}' | py 'd["id"]')" || fail "couldn't make a key"
public_key="$("$A" keys --json | py "[k for k in d if k['id'] == '$key_id'][0]['public_key']")"
ssh_port="$(free_port)"; fwd_port="$(free_port)"; sshd="ainkrad-e2e-sshd-$$"
# A throwaway password, spaces and all, for the user `pw`.
pw_secret="e2e pass $(python3 -c 'import secrets; print(secrets.token_hex(8))')"
# Through a file, not the command line, which other users of this computer can read.
(umask 077 && printf 'PW=%s\n' "$pw_secret" > "$T/sshd.env")
docker run -d -q --rm --name "$sshd" -p "127.0.0.1:$ssh_port:22" -e KEY="$public_key" --env-file "$T/sshd.env" alpine:3 sh -c '
  apk add -q --no-cache openssh-server >/dev/null && ssh-keygen -A >/dev/null \
  && adduser -D e2e && echo "e2e:$(head -c 18 /dev/urandom | base64)" | chpasswd >/dev/null \
  && mkdir -m 700 /home/e2e/.ssh && echo "$KEY" > /home/e2e/.ssh/authorized_keys \
  && chmod 600 /home/e2e/.ssh/authorized_keys && chown -R e2e /home/e2e/.ssh \
  && adduser -D pw && echo "pw:$PW" | chpasswd >/dev/null \
  && exec /usr/sbin/sshd -D -e -o AllowTcpForwarding=yes -o PasswordAuthentication=yes' >/dev/null \
  || fail "couldn't start sshd in Docker"
until_ 120 banner "$ssh_port" || fail "sshd didn't come up: $(docker logs "$sshd" 2>&1 | tail -5)"
# ssh finds ~ from the user database, not HOME: a wrapper first on the machine's PATH keeps
# this run's host keys in $T, never in ~/.ssh/known_hosts (the jump hop runs `ssh` from PATH
# too). And no agent: only Core's key logs in.
mkdir -p "$T/bin"
# `exec -a ssh`: ssh starts the jump hop as its own argv[0], so that must find the wrapper.
printf '#!/usr/bin/env bash\nexec -a ssh %s -o UserKnownHostsFile=%s "$@"\n' "$(command -v ssh)" "$T/known_hosts" > "$T/bin/ssh"
chmod +x "$T/bin/ssh"
kill "$machine_pid"; wait "$machine_pid" 2>/dev/null || true
env -u SSH_AUTH_SOCK PATH="$T/bin:$PATH" "$A" machine run >> "$T/machine.log" 2>&1 & machine_pid=$!
until_ 60 online || fail "the machine didn't come back"
"$A" host add "e2e@127.0.0.1:$ssh_port" --name box --key e2e >/dev/null || fail "host add failed"
host_id() { "$A" hosts --json | py "[h for h in d if h['name'] == '$1'][0]['id']"; }
box_id="$(host_id box)"
"$A" api PATCH "/hosts/$box_id" "{\"options\":{\"StrictHostKeyChecking\":\"accept-new\"},\"forwards\":[{\"local_port\":$fwd_port,\"remote_host\":\"127.0.0.1\",\"remote_port\":22}]}" >/dev/null \
  || fail "couldn't set box's options"
# host_terminal <host id> <field>: the field of that host's newest terminal.
host_terminal() { "$A" terminals --all --json | py "([t for t in d if t.get('host_id') == '$1'] + [{}])[0].get('$2')"; }
"$A" ssh box -m e2e-machine < "$T/one.in" > "$T/ssh.out" 2> "$T/ssh.err" & term_pids="$!"
exec 3> "$T/one.in"
printf "printf 'e2e-ssh:%%s\\\\n' \"\$(whoami)\"\n" >&3
until_ 60 grep -q 'e2e-ssh:e2e' "$T/ssh.out" || fail "ssh didn't log in: $(cat "$T/ssh.out" "$T/ssh.err")"
[ "$(host_terminal "$box_id" path)" = "$HOME" ] || fail "ssh doesn't run at home: $(host_terminal "$box_id" path)"
files="$AINKRAD_MACHINE_DIR/term-files/$(host_terminal "$box_id" id)"
host_field() { "$A" hosts --json | py "[h for h in d if h['id'] == '$1'][0].get('$2')"; }
logged_in() { [ "$(host_field "$box_id" last_connected_at)" != None ]; }
until_ 10 logged_in || fail "logging in didn't set box's last_connected_at"
[ "$(python3 -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$files/key")" = 0o600 ] \
  || fail "the key isn't a private file in $files"
until_ 30 banner "$fwd_port" || fail "the forward on $fwd_port doesn't reach the host's sshd"
printf 'exit 7\n' >&3
exec 3>&-
done_with "$term_pids"; term_pids=""
grep -q "exit code 7" "$T/ssh.err" || fail "ssh didn't say how it ended: $(cat "$T/ssh.err")"
[ -e "$files" ] && fail "the terminal's files are still in $files"
pass "box logged in with Core's key; the forward worked; its key file is gone"

inner_id="$("$A" api POST /hosts "{\"name\":\"inner\",\"user\":\"e2e\",\"hostname\":\"127.0.0.1\",\"port\":22,\"auth\":{\"kind\":\"key\",\"key_id\":\"$key_id\"},\"jump_host_id\":\"$box_id\",\"options\":{\"StrictHostKeyChecking\":\"accept-new\"}}" | py 'd["id"]')" \
  || fail "couldn't add the inner host"
"$A" ssh inner -m e2e-machine < "$T/one.in" > "$T/jump.out" 2> "$T/jump.err" & term_pids="$!"
exec 3> "$T/one.in"
# Through the jump, the inner sshd sees the jump host itself (127.0.0.1) as the client.
printf "printf 'e2e-jump:%%s\\\\n' \"\${SSH_CONNECTION%%%% *}\"\n" >&3
until_ 60 grep -q 'e2e-jump:127.0.0.1' "$T/jump.out" || fail "the jump didn't work: $(cat "$T/jump.out" "$T/jump.err")"
files="$AINKRAD_MACHINE_DIR/term-files/$(host_terminal "$inner_id" id)"
[ -f "$files/ssh_config" ] || fail "no jump config in $files"
[ "$("$A" api POST "/hosts/$inner_id/check" '{}' | py 'd["status"]')" = behind_jump ] \
  || fail "inner isn't behind_jump: $(host_field "$inner_id" status)"
printf 'exit\n' >&3
exec 3>&-
done_with "$term_pids"; term_pids=""
[ -e "$files" ] && fail "the jump's files are still in $files"
for where in "$T/core.log" "$T/machine.log"; do
  grep -q "PRIVATE KEY" "$where" && fail "a private key is in $where"
done
docker exec ainkrad-pg pg_dump -U postgres "$db" | grep -q "PRIVATE KEY" && fail "a private key is in the database unencrypted"
# ssh-keygen -F finds hashed entries too (Ubuntu's ssh_config hashes known_hosts).
ssh-keygen -F "[127.0.0.1]:$ssh_port" -f "$T/known_hosts" >/dev/null \
  || fail "ssh didn't keep this run's host keys in $T/known_hosts"
pass "inner logged in through box; no private key in the logs or the database"

# A stored password: ssh's first password prompt is answered from a private file, once.
printf '%s\n' "$pw_secret" | "$A" host add "pw@127.0.0.1:$ssh_port" --name pwbox --password > "$T/pwadd.out" \
  || fail "host add --password failed"
pw_id="$(host_id pwbox)"
[ "$(host_field "$pw_id" has_password)" = True ] || fail "pwbox has no stored password"
"$A" ssh pwbox -m e2e-machine < "$T/one.in" > "$T/pw.out" 2> "$T/pw.err" & term_pids="$!"
exec 3> "$T/one.in"
printf "printf 'e2e-pw:%%s\\\\n' \"\$(whoami)\"\n" >&3
until_ 60 grep -q 'e2e-pw:pw' "$T/pw.out" || fail "the stored password didn't log in: $(cat "$T/pw.out" "$T/pw.err")"
files="$AINKRAD_MACHINE_DIR/term-files/$(host_terminal "$pw_id" id)"
[ -e "$files/password" ] && fail "the password file outlived its one answer"
printf 'exit\n' >&3
exec 3>&-
done_with "$term_pids"; term_pids=""
[ -e "$files" ] && fail "the password's folder is still in $files"
pass "pwbox logged in with its stored password; the file went after one answer"

# A wrong stored password: ssh asks again in the terminal, and the typed one logs in.
"$A" api PATCH "/hosts/$pw_id" '{"password":"not it"}' >/dev/null || fail "couldn't change the password"
"$A" ssh pwbox -m e2e-machine < "$T/one.in" > "$T/pw2.out" 2> "$T/pw2.err" & term_pids="$!"
exec 3> "$T/one.in"
until_ 60 grep -q "password: " "$T/pw2.out" || fail "no second password prompt: $(cat "$T/pw2.out" "$T/pw2.err")"
printf '%s\n' "$pw_secret" >&3
printf "printf 'e2e-pw2:%%s\\\\n' \"\$(whoami)\"\n" >&3
until_ 60 grep -q 'e2e-pw2:pw' "$T/pw2.out" || fail "the typed password didn't log in: $(cat "$T/pw2.out" "$T/pw2.err")"
grep -qF "$pw_secret" "$T/pw2.out" && fail "the typed password was shown"
printf 'exit\n' >&3
exec 3>&-
done_with "$term_pids"; term_pids=""
for where in "$T/core.log" "$T/machine.log" "$T/pwadd.out" "$T/pw.out" "$T/pw.err"; do
  grep -qF "$pw_secret" "$where" && fail "the password is in $where"
done
docker exec ainkrad-pg pg_dump -U postgres "$db" | grep -qF "$pw_secret" && fail "the password is in the database unencrypted"
"$A" hosts --json | grep -qF "$pw_secret" && fail "the password is in ainkrad hosts"
pass "a wrong stored password asks again; the password is in no log, answer or dump"

# A host key not known yet, with StrictHostKeyChecking=ask: its yes/no is asked in the terminal
# (never answered with the password), then the stored password still logs in.
printf '%s\n' "$pw_secret" | "$A" host add "pw@127.0.0.1:$ssh_port" --name pwask --password >/dev/null \
  || fail "host add --password failed"
"$A" api PATCH "/hosts/$(host_id pwask)" '{"options":{"StrictHostKeyChecking":"ask"}}' >/dev/null \
  || fail "couldn't set pwask to ask"
mv "$T/known_hosts" "$T/known_hosts.before"
"$A" ssh pwask -m e2e-machine < "$T/one.in" > "$T/pw3.out" 2> "$T/pw3.err" & term_pids="$!"
exec 3> "$T/one.in"
until_ 60 grep -q "(yes/no" "$T/pw3.out" || fail "no host-key question: $(cat "$T/pw3.out" "$T/pw3.err")"
printf 'yes\n' >&3
printf "printf 'e2e-pw3:%%s\\\\n' \"\$(whoami)\"\n" >&3
until_ 60 grep -q 'e2e-pw3:pw' "$T/pw3.out" || fail "the stored password didn't log in after the host key: $(cat "$T/pw3.out" "$T/pw3.err")"
grep -qF "$pw_secret" "$T/pw3.out" && fail "the password was shown"
printf 'exit\n' >&3
exec 3>&-
done_with "$term_pids"; term_pids=""
ssh-keygen -F "[127.0.0.1]:$ssh_port" -f "$T/known_hosts" >/dev/null || fail "the accepted host key wasn't kept in $T/known_hosts"
pass "a new host key is asked in the terminal; the stored password logs in after it"

step "12. lore: two devices edit one note (merge, then a 409), search, a backlink, Trash, versions"
# call_to <file> <token> <METHOD> <path> [json]: prints the status; the answer goes to <file>.
call_to() {
  curl -s -o "$1" -w '%{http_code}' -X "$3" -H "authorization: Bearer $2" \
    -H 'content-type: application/json' "$url/api$4" ${5:+--data "$5"}
}
# lore_call <token> <METHOD> <path> [json]: call_to $T/lore.json.
lore_call() { call_to "$T/lore.json" "$@"; }
# race <a.status> <a args…> -- <b.status> <b args…>: two calls at once, each to its own files.
race() {
  local a=() b=()
  while [ "$1" != -- ]; do a+=("$1"); shift; done; shift
  b=("$@")
  call_to "${a[0]%.status}.json" "${a[@]:1}" > "${a[0]}" & local pa=$!
  call_to "${b[0]%.status}.json" "${b[@]:1}" > "${b[0]}" & local pb=$!
  wait "$pa" "$pb"
}
# body <base_version> <lines…>: a save's JSON, one line each.
body() { python3 -c 'import json, sys; print(json.dumps({"base_version": int(sys.argv[1]), "body": "".join(l + "\n" for l in sys.argv[2:])}))' "$@"; }
laptop_token="$(py 'd["token"]' < "$AINKRAD_CLI_CONFIG")"
air_code="$(cd apps/core && core_env "$core_bin" pair 2>/dev/null | head -1)"
air_token="$(curl -sf -H 'content-type: application/json' "$url/api/pair/claim" \
  --data "{\"code\":\"$air_code\",\"name\":\"air-mac\",\"kind\":\"app\",\"platform\":\"macos-arm64\"}" | py 'd["token"]')" \
  || fail "couldn't pair a second app"
# Both devices' first Lore calls at once: one set of seeded folders and templates.
race "$T/s1.status" "$laptop_token" GET /lore/folders -- "$T/s2.status" "$air_token" GET /lore/notes
[ "$(cat "$T/s1.status")$(cat "$T/s2.status")" = 200200 ] \
  || fail "a first seed at once failed: $(cat "$T/s1.json" "$T/s2.json")"
templates_id="$("$A" api GET /lore/folders | py '",".join(f["id"] for f in d if f.get("kind") == "templates")')"
[ "$("$A" api GET /lore/folders | py 'sorted(f["kind"] for f in d if f.get("kind"))')" = "['daily', 'templates']" ] \
  && [ "$("$A" api GET "/lore/notes?folder=$templates_id" | py 'sorted(n["title"] for n in d)')" = "['Checklist', 'Daily', 'Meeting']" ] \
  || fail "two first seeds at once seeded twice: $("$A" api GET /lore/folders)"
"$A" notes | grep -q "^No notes" || fail "a fresh Core lists notes: $("$A" notes)"
# Today's note asked by both at once: one note.
race "$T/t1.status" "$laptop_token" GET "/lore/today?date=2031-01-02" -- "$T/t2.status" "$air_token" GET "/lore/today?date=2031-01-02"
[ "$(py 'd["id"]' < "$T/t1.json")" = "$(py 'd["id"]' < "$T/t2.json")" ] \
  && [ "$("$A" api GET /lore/notes | py 'sum(1 for n in d if n.get("day") == "2031-01-02")')" = 1 ] \
  || fail "two todays at once made two notes: $(cat "$T/t1.json" "$T/t2.json")"
pass "two first seeds at once seed once; two todays at once make one note"
note_id="$(printf '# Release\n## Before\n- one\n## What is new\n- two\n' | "$A" note new "Release 2.4" --json | py 'd["id"]')" \
  || fail "note new failed"
"$A" note new "Harbor deploy" --json < <(printf 'Follow the [[Release 2.4]] list.\n') >/dev/null || fail "note new failed"
status="$(lore_call "$laptop_token" PATCH "/lore/notes/$note_id" "$(body 1 '# Release' '## Before' '- one' '## What is new' '- two' '- three')")"
[ "$status" = 200 ] || fail "the laptop's save answered $status: $(cat "$T/lore.json")"
status="$(lore_call "$air_token" PATCH "/lore/notes/$note_id" "$(body 1 '# Release' '## Before' '- ONE' '## What is new' '- two')")"
[ "$status" = 200 ] || fail "air-mac's stale save answered $status: $(cat "$T/lore.json")"
[ "$(py '(d["merged_from"]["device"], "- ONE\n" in d["body"] and "- three\n" in d["body"], d["version"])' < "$T/lore.json")" = "('e2e-laptop', True, 3)" ] \
  || fail "no clean merge: $(cat "$T/lore.json")"
lore_call "$laptop_token" PATCH "/lore/notes/$note_id" "$(body 3 '# Release' '## Before' '- 1' '## What is new' '- two' '- three')" >/dev/null
status="$(lore_call "$air_token" PATCH "/lore/notes/$note_id" "$(body 3 '# Release' '## Before' '- uno' '## What is new' '- two' '- three')")"
[ "$status" = 409 ] || fail "the same line on both answered $status: $(cat "$T/lore.json")"
[ "$(py '(d["conflict"]["regions"][0]["head"], d["conflict"]["regions"][0]["yours"], d["conflict"]["head"]["version"])' < "$T/lore.json")" = "('- 1\n', '- uno\n', 4)" ] \
  || fail "the 409 doesn't carry both sides: $(cat "$T/lore.json")"
# Texts without a final newline: a line added after the last one stays its own line.
raw() { python3 -c 'import json, sys; print(json.dumps({"base_version": int(sys.argv[1]), "body": sys.argv[2]}))' "$1" "$(printf '%b' "$2")"; }
glue_id="$(printf 'a\nb' | "$A" note new "Glue" --json | py 'd["id"]')" || fail "note new failed"
lore_call "$laptop_token" PATCH "/lore/notes/$glue_id" "$(raw 1 'a\nb\nc')" >/dev/null
status="$(lore_call "$air_token" PATCH "/lore/notes/$glue_id" "$(raw 1 'A\nb')")"
[ "$status" = 200 ] && [ "$(py 'd["body"]' < "$T/lore.json")" = "$(printf 'A\nb\nc')" ] \
  || fail "a merge without final newlines glued lines ($status): $(cat "$T/lore.json")"
# Two saves from one base at the same moment: the second waits for the first, then merges.
race_id="$(printf 'a\nb\nc\n' | "$A" note new "Race" --json | py 'd["id"]')" || fail "note new failed"
race "$T/r1.status" "$laptop_token" PATCH "/lore/notes/$race_id" "$(body 1 A b c)" \
  -- "$T/r2.status" "$air_token" PATCH "/lore/notes/$race_id" "$(body 1 a b C)"
[ "$(cat "$T/r1.status")$(cat "$T/r2.status")" = 200200 ] \
  || fail "two saves at once: $(cat "$T/r1.status" "$T/r1.json" "$T/r2.status" "$T/r2.json")"
[ "$("$A" api GET "/lore/notes/$race_id" | py '(d["version"], d["body"])')" = "(3, 'A\\nb\\nC\\n')" ] \
  || fail "two saves at once lost a line: $("$A" api GET "/lore/notes/$race_id")"
pass "a stale save from air-mac merged the laptop's line; the same line on both is a 409 with both; no glued lines; two saves at once keep both"

[ "$("$A" notes --search three --json | py '(d[0]["note"]["title"], d[0]["snippet"])')" = "('Release 2.4', 'three')" ] \
  || fail "search didn't find 'three' on its own line: $("$A" notes --search three)"
[ "$("$A" api GET "/lore/notes/$note_id/links" | py 'd["linked"][0]["note"]["title"]')" = "Harbor deploy" ] \
  || fail "no backlink from Harbor deploy"
"$A" note show "release 2.4" | grep -q '^- 1$' || fail "note show didn't print the body"
"$A" note today | grep -q '^## Plan$' || fail "note today didn't print the Daily template"
# Search uses the GIN index on notes.search (seq scans off, as on a big table).
docker exec ainkrad-pg psql -U postgres -d "$db" -At \
  -c "SET enable_seqscan = off" \
  -c "EXPLAIN SELECT id FROM notes WHERE search @@ websearch_to_tsquery('english', 'three')" \
  | grep -q notes_search_index || fail "search doesn't use notes_search_index"
pass "search, a backlink, note show and note today; search uses its index"

"$A" api DELETE "/lore/notes/$note_id" >/dev/null || fail "couldn't trash the note"
"$A" notes --json | grep -qF "$note_id" && fail "a trashed note is still listed"
"$A" api GET "/lore/notes?trashed=true" | grep -qF "$note_id" || fail "the note isn't in Trash"
"$A" api POST "/lore/notes/$note_id/restore" >/dev/null || fail "couldn't restore the note"
"$A" notes --json | grep -qF "$note_id" || fail "the restored note isn't listed"
[ "$("$A" api GET "/lore/notes/$note_id/versions" | py '[(v["n"], v["kind"], v["device"]) for v in d]')" \
  = "[(4, 'edited', 'e2e-laptop'), (3, 'merged', 'air-mac'), (2, 'edited', 'e2e-laptop'), (1, 'created', 'e2e-laptop')]" ] \
  || fail "versions: $("$A" api GET "/lore/notes/$note_id/versions")"
"$A" events | python3 -c 'import json, sys; bad = [e for e in map(json.loads, sys.stdin) if e["kind"].startswith("note") and "body" in e["data"]]; sys.exit(1 if bad else 0)' \
  || fail "a note event carries a body"
pass "Trash and restore; every version with its device; no body in any event"

step "13. AI access: a session's notes tools search, read and write; History names the session"
ai_session() { # ai_session <out file>: runs "notes: Release 2.4" on demo; sets ai_sid once its turn ended.
  "$A" run -p demo "notes: Release 2.4" < /dev/null > "$1" 2>&1 & run_pid=$!
  until_ 60 grep -qE 'ses_[0-9A-Z]+' "$1" || fail "no session: $(cat "$1")"
  ai_sid="$(grep -oE 'ses_[0-9A-Z]+' "$1" | head -1)"
  until_ 60 state_is "$ai_sid" waiting || fail "the notes turn didn't end: $(session "$ai_sid")"
  done_with "$run_pid"; run_pid=""
}
ai_session "$T/ai.out"; ai_id="$ai_sid"
"$A" api GET "/sessions/$ai_id/updates?limit=500" > "$T/ai.json"
grep -q "Tools: notes_search, notes_read, notes_write. Found [1-9][0-9]* note(s). Read version 4. Saved .Release 2.4. as version 5." "$T/ai.json" \
  || fail "the notes tools didn't search, read and write: $(cat "$T/ai.json")"
[ "$("$A" api GET "/lore/notes/$note_id/versions" | py '(d[0]["n"], d[0]["device"])')" = "(5, 'AI Session · demo')" ] \
  || fail "History doesn't name the AI Session: $("$A" api GET "/lore/notes/$note_id/versions")"
"$A" note show "Release 2.4" | grep -q '^- added by an AI Session$' || fail "the AI Session's line isn't in the note"
machine_token="$(py 'd["token"]' < "$AINKRAD_MACHINE_DIR/credentials.json")"
grep -q '"name":"lore"' "$AINKRAD_MACHINE_DIR/logs/$ai_id.log" || fail "the agent got no notes tools: $(cat "$AINKRAD_MACHINE_DIR/logs/$ai_id.log")"
for where in "$T/core.log" "$T/machine.log" "$AINKRAD_MACHINE_DIR/logs/$ai_id.log" "$T/ai.json"; do
  grep -qF "$machine_token" "$where" && fail "the machine token is in $where"
  grep -qF "added by an AI Session" "$where" && fail "a note body is in $where"
done
pass "searched, read and wrote; version 5 by AI Session · demo; no token or body in a log"

"$A" api PATCH /lore/settings '{"ai_access":false}' >/dev/null || fail "couldn't turn AI access off"
status="$(curl -s -o "$T/off.json" -w '%{http_code}' -H "authorization: Bearer $machine_token" \
  -H "x-ainkrad-session: $ai_id" "$url/api/runner/lore/search?q=release")"
[ "$status" = 403 ] || fail "AI access off still answered $status: $(cat "$T/off.json")"
ai_session "$T/ai-off.out"; off_id="$ai_sid"
grep -q '^mcpServers: ' "$AINKRAD_MACHINE_DIR/logs/$off_id.log" \
  && fail "AI access off still gave the notes tools: $(cat "$AINKRAD_MACHINE_DIR/logs/$off_id.log")"
"$A" api PATCH /lore/settings '{"ai_access":true}' >/dev/null || fail "couldn't turn AI access back on"
pass "off: the machine's notes calls are refused and new sessions get no notes tools"

ok "e2e passed"
