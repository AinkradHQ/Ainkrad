# shellcheck shell=bash disable=SC2154 # the variables are e2e.sh's
# e2e steps 13b to 13e, sourced by scripts/commands/e2e.sh after lore.sh: the Brain's record of the sessions
# above. It uses their helpers and variables, with Core (the stand-in model, BRAIN_MODEL=words) running.

step "13b. brain: the first session's prompt is found, by the CLI and by a session's own tool; the model has read the record"
# said <query> <expression>: the expression over the hits of a search.
said() { "$A" brain search "$1" --json | py "$2"; }
found() { [ "$(said 'make a change' 'len(d)')" != 0 ]; }
until_ 30 found \
  || fail "the record doesn't hold the first prompt: $("$A" brain search 'make a change')"
[ "$(said 'make a change' '[h["origin"] for h in d if h["session_id"] == "'"$id"'"][0]')" = typed ] \
  || fail "the first session's prompt isn't a typed row: $("$A" brain search 'make a change' --json)"
# What `record_search` asks Core, as the machine for one of its sessions.
status="$(curl -s -o "$T/record.json" -w '%{http_code}' -H "authorization: Bearer $machine_token" \
  -H "x-ainkrad-session: $id" "$url/api/runner/brain/record?q=make%20a%20change")"
{ [ "$status" = 200 ] && [ "$(py 'len(d) > 0' < "$T/record.json")" = True ]; } \
  || fail "a session's search of the record answered $status: $(cat "$T/record.json")"
read_all() { [ "$("$A" brain status --json | py 'd.get("model") == "words" and d["embedded"] > 0')" = True ]; }
until_ 30 read_all || fail "the model didn't read the record: $("$A" brain status)"
pass "found by its words, from the CLI and from a session; $("$A" brain status --json | py 'd["embedded"]') of $("$A" brain status --json | py 'd["messages"]') messages read by the model"

step "13c. brain: a sentence saved with the CLI and one typed in a session are told to the next session, before its first prompt"
"$A" brain remember "Use pnpm in demo, never npm" -p demo --why "The lockfile is pnpm's" >/dev/null \
  || fail "couldn't save a memory"
# told <prompt> <out file>: starts a session on demo with that prompt; sets told_id.
told() {
  "$A" run -p demo "$1" < /dev/null > "$2" 2>&1 & run_pid=$!
  until_ 60 grep -qE 'ses_[0-9A-Z]+' "$2" || fail "no session: $(cat "$2")"
  told_id="$(grep -oE 'ses_[0-9A-Z]+' "$2" | head -1)"
}
# stop: ends the session `told` started.
stop() { "$A" end "$told_id" >/dev/null || fail "couldn't end $told_id"; done_with "$run_pid"; run_pid=""; }
memories() { "$A" brain memories --json | py "$1"; }
told "remember everywhere: keep answers short and plain" "$T/remember.out"
both() { [ "$(memories 'len(d)')" = 2 ]; }
until_ 30 both || fail "what the prompt asked to remember wasn't saved: $("$A" brain memories)"
[ "$(memories '(d[0]["via"], d[0].get("project_id"), d[0]["source"]["session_id"])')" = "('session', None, '$told_id')" ] \
  || fail "the typed memory isn't everywhere, from its session: $("$A" brain memories --json)"
stop
told "say hello" "$T/told.out"
log="$AINKRAD_MACHINE_DIR/logs/$told_id.log"
until_ 30 grep -q '^prompt: ' "$log" || fail "the agent got nothing before its prompt: $(cat "$log")"
grep '^prompt: ' "$log" | grep -F "keep answers short and plain." | grep -F "Use pnpm in demo, never npm Why: The lockfile is pnpm's" \
  | grep -qF '"say hello"]' || fail "the agent wasn't told both memories before the prompt: $(grep '^prompt: ' "$log")"
"$A" api GET "/sessions/$told_id/updates?limit=500" | grep -q "Notes from Ainkrad" \
  && fail "the brief is in the session's history"
[ "$(memories 'all(m["given"] >= 1 for m in d)')" = True ] || fail "the memories don't count the session: $("$A" brain memories)"
stop
pass "2 memories (CLI, typed in a session) in front of the next session's first prompt, and not in its history"

step "13d. brain: a fact about a file the agent changes needs a recheck, is told with its date, and is confirmed"
"$A" brain remember "The demo keeps its notes in notes.txt" -p demo --kind fact >/dev/null || fail "couldn't save a fact"
fact() { memories '[m for m in d if m["kind"] == "fact"][0]'"$1"; }
told "make a change" "$T/recheck.out"
until_ 60 asking "$told_id" "Write notes.txt" || fail "no ask to write notes.txt: $(session "$told_id")"
"$A" answer "$told_id" allow >/dev/null || fail "answer failed"
until_ 60 asking "$told_id" "Edit README.md" || fail "no second ask: $(session "$told_id")"
"$A" answer "$told_id" allow >/dev/null || fail "the second answer failed"
doubted() { [ "$(fact '.get("recheck", {}).get("file")')" = notes.txt ]; }
until_ 60 doubted || fail "the fact about notes.txt needs no recheck: $("$A" brain memories --json)"
"$A" brain memories | grep -qF "(needs a recheck: notes.txt changed)" || fail "the list doesn't say so: $("$A" brain memories)"
stop
told "say hello" "$T/dated.out"
log="$AINKRAD_MACHINE_DIR/logs/$told_id.log"
until_ 30 grep -q '^prompt: ' "$log" || fail "the agent got nothing before its prompt: $(cat "$log")"
grep '^prompt: ' "$log" | grep -F "(notes.txt was changed on " \
  | grep -qF ", after this was noted. Check this still holds before you rely on it.) The demo keeps its notes in notes.txt" \
  || fail "the agent was told the fact as a fact: $(grep '^prompt: ' "$log")"
stop
"$A" api POST "/brain/memories/$(fact '["id"]')/confirm" >/dev/null || fail "couldn't confirm the fact"
[ "$(memories '[(m.get("recheck"), m["confirmed"]) for m in d if m["kind"] == "fact"][0]')" = "(None, 1)" ] \
  || fail "the confirmed fact still needs a recheck: $("$A" brain memories --json)"
pass "notes.txt changed in a session: the fact needed a recheck, the next session was told it with its date, confirmed once"

step "13e. brain: the writer (a stand-in) picks a memory for a prompt, and the agent is told it with that prompt"
# The stand-in answers every call with the first note it was given.
writer_port="$(free_port)"
python3 -c '
import http.server, json, sys
class Picks(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers["content-length"]))
        body = json.dumps({"choices": [{"message": {"content": "[1]"}}]}).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), Picks).serve_forever()' "$writer_port" & writer_pid=$!
"$A" api PUT /brain/writer "{\"address\":\"http://127.0.0.1:$writer_port/v1\",\"model\":\"stand-in\"}" >/dev/null \
  || fail "couldn't set the writer"
told "make a change" "$T/remind.out"
until_ 60 asking "$told_id" "Write notes.txt" || fail "no ask to write notes.txt: $(session "$told_id")"
"$A" answer "$told_id" allow >/dev/null || fail "answer failed"
until_ 60 asking "$told_id" "Edit README.md" || fail "no second ask: $(session "$told_id")"
"$A" answer "$told_id" allow >/dev/null || fail "the second answer failed"
until_ 60 state_is "$told_id" waiting || fail "the first turn didn't end: $(session "$told_id")"
"$A" say "$told_id" "install the dependencies and build the demo" < /dev/null > "$T/remind-say.out" 2>&1 \
  || fail "say failed: $(cat "$T/remind-say.out")"
log="$AINKRAD_MACHINE_DIR/logs/$told_id.log"
reminded() {
  grep '^prompt: ' "$log" | grep -F "install the dependencies and build the demo" \
    | grep -qF "(From Ainkrad, not the person: these notes, kept for them, bear on what they ask now:"
}
until_ 30 reminded || fail "the agent wasn't told a memory with the prompt: $(grep '^prompt: ' "$log")"
[ "$(memories 'sum(m["matched"] for m in d)')" = 1 ] || fail "the pick isn't counted as a use: $("$A" brain memories --json)"
stop
"$A" api PUT /brain/writer '{"address":"","model":""}' >/dev/null || fail "couldn't switch the writer off"
kill "$writer_pid"; wait "$writer_pid" 2>/dev/null || true; writer_pid=""
pass "the stand-in writer picked 1 memory, the agent heard it before the prompt, and it counts as used once"
