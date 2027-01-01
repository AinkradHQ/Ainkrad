# shellcheck shell=bash disable=SC2154 # the variables are e2e.sh's
# e2e steps 12-13, sourced by scripts/commands/e2e.sh: Lore between two devices, and an AI Session's
# notes tools. They use its helpers and variables, with Core, the CLI and the machine running.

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
grep -q "Tools: notes_search, notes_read, notes_write, record_search. Found [1-9][0-9]* note(s). Read version 4. Saved .Release 2.4. as version 5." "$T/ai.json" \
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
token_file="$AINKRAD_MACHINE_DIR/mcp/$ai_id.token"
grep -qF "AINKRAD_MCP_TOKEN_FILE=$token_file" "$AINKRAD_MACHINE_DIR/logs/$ai_id.log" \
  || fail "the notes tools didn't get their token as a file: $(cat "$AINKRAD_MACHINE_DIR/logs/$ai_id.log")"
[ "$(python3 -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$token_file")" = 0o600 ] \
  || fail "$token_file isn't 0600"
"$A" end "$ai_id" >/dev/null || fail "couldn't end $ai_id"
until_ 30 test ! -e "$token_file" || fail "the token file outlived its session"
pass "searched, read and wrote; version 5 by AI Session · demo; the token only in a 0600 file, gone with the session; no token or body in a log"

"$A" api PATCH /lore/settings '{"ai_access":false}' >/dev/null || fail "couldn't turn AI access off"
status="$(curl -s -o "$T/off.json" -w '%{http_code}' -H "authorization: Bearer $machine_token" \
  -H "x-ainkrad-session: $ai_id" "$url/api/runner/lore/search?q=release")"
[ "$status" = 403 ] || fail "AI access off still answered $status: $(cat "$T/off.json")"
ai_session "$T/ai-off.out"; off_id="$ai_sid"
grep -q '^mcpServers: ' "$AINKRAD_MACHINE_DIR/logs/$off_id.log" \
  && fail "AI access off still gave the notes tools: $(cat "$AINKRAD_MACHINE_DIR/logs/$off_id.log")"
"$A" api PATCH /lore/settings '{"ai_access":true}' >/dev/null || fail "couldn't turn AI access back on"
pass "off: the machine's notes calls are refused and new sessions get no notes tools"
