# shellcheck shell=bash disable=SC2154 # the variables are e2e.sh's
# e2e step 13b, sourced by scripts/commands/e2e.sh after lore.sh: the Brain's record of the sessions
# above. It uses their helpers and variables, with Core (the stand-in model, BRAIN_MODEL=words) running.

step "13b. brain: the first session's prompt is found, by the CLI and by a session's own tool; the model has read the record"
# said <query> <expression>: the expression over the hits of a search.
said() { "$A" brain search "$1" --json | py "$2"; }
until_ 30 bash -c "[ \"\$('$A' brain search 'make a change' --json | python3 -c 'import json, sys; print(len(json.load(sys.stdin)))')\" != 0 ]" \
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
