# shellcheck shell=bash disable=SC2154 # the variables are e2e.sh's
# e2e step 14, sourced by scripts/commands/e2e.sh: Core's backups for real (pg_dump, pg_restore,
# psql). A note is backed up, changed, and restored; restore refuses without a confirmation and
# while Core runs; a truncated backup fails without changing anything; Back Up Now keeps its last 3.
# Uses its helpers and variables.

step "14. backups: back up, change a note, restore it; refusals; a truncated backup; retention"
backups="$T/backups"
mode() { python3 -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$1"; }
note_body() { "$A" api GET "/lore/notes/$1" | py 'd["body"]'; }
kept_id="$(printf 'Kept as it was.\n' | "$A" note new "Backup check" --json | py 'd["id"]')" || fail "note new failed"
"$A" core backup > "$T/backup.out" || fail "core backup failed: $(cat "$T/backup.out")"
first="$(grep -oE 'manual-[0-9TZ:.-]+\.dump' "$T/backup.out" | head -1)"
[ -n "$first" ] && [ -f "$backups/$first" ] || fail "no backup in $backups: $(cat "$T/backup.out"; ls -la "$backups")"
[ "$(mode "$backups")" = 0o700 ] && [ "$(mode "$backups/$first")" = 0o600 ] || fail "the backups aren't private: $(ls -la "$backups")"
partials=("$backups"/.*.partial)
[ -e "${partials[0]}" ] && fail "a temporary dump was left: $(ls -a "$backups")"
"$A" api PATCH "/lore/notes/$kept_id" '{"base_version":1,"body":"Changed after the backup.\n"}' >/dev/null || fail "couldn't change the note"
[ "$(note_body "$kept_id")" = "Changed after the backup." ] || fail "the note didn't change"

# Restore refuses without a typed confirmation, and while Core answers on its port.
(cd apps/core && core_env "$core_bin" restore "$first" < /dev/null) > "$T/restore.out" 2>&1 \
  && fail "restore ran without a confirmation: $(cat "$T/restore.out")"
grep -q "Nothing was changed. Type restore" "$T/restore.out" || fail "no confirmation refusal: $(cat "$T/restore.out")"
(cd apps/core && core_env "$core_bin" restore "$first" --yes < /dev/null) > "$T/restore.out" 2>&1 \
  && fail "restore ran while Core runs: $(cat "$T/restore.out")"
grep -q "Core is running" "$T/restore.out" || fail "no live-Core refusal: $(cat "$T/restore.out")"
safeties=("$backups"/before-restore-*)
[ -e "${safeties[0]}" ] && fail "a refused restore made a safety backup"

kill "$core_pid"; wait "$core_pid" 2>/dev/null || true; core_pid=""
(cd apps/core && core_env "$core_bin" restore "$first" --yes < /dev/null) > "$T/restore.out" 2>&1 \
  || fail "restore failed: $(cat "$T/restore.out")"
safeties=("$backups"/before-restore-*)
safety="$(basename "${safeties[0]}")"
[ -e "${safeties[0]}" ] || fail "restore made no safety backup: $(cat "$T/restore.out")"
grep -qF "$safety" "$T/restore.out" || fail "restore didn't name its safety backup: $(cat "$T/restore.out")"
grep -q "Migrated" "$T/restore.out" || fail "restore didn't migrate: $(cat "$T/restore.out")"
start_core
[ "$(note_body "$kept_id")" = "Kept as it was." ] || fail "the restore didn't bring the note back: $(note_body "$kept_id")"
until_ 60 online || fail "the machine didn't come back after the restore"
pass "$first restored over a changed note; refused without --yes and while Core ran; safety copy $safety"

# A truncated copy: psql gets part of the backup and no COMMIT, so nothing changes; a safety copy is
# still made first.
"$A" api PATCH "/lore/notes/$kept_id" '{"base_version":1,"body":"Changed again.\n"}' >/dev/null \
  || fail "couldn't change the note again: $("$A" api GET "/lore/notes/$kept_id")"
kill "$core_pid"; wait "$core_pid" 2>/dev/null || true; core_pid=""
size="$(wc -c < "$backups/$first")"
head -c "$((size - 64))" "$backups/$first" > "$T/truncated.dump"
(cd apps/core && core_env "$core_bin" restore "$T/truncated.dump" --yes < /dev/null) > "$T/restore.out" 2>&1 \
  && fail "a truncated backup restored: $(cat "$T/restore.out")"
grep -q "The restore failed and the database was left as it was" "$T/restore.out" \
  || fail "the truncated restore didn't say the database was left as it was: $(cat "$T/restore.out")"
safeties=("$backups"/before-restore-*)
[ "${#safeties[@]}" = 2 ] || fail "the truncated restore made no safety copy: $(ls "$backups")"
start_core
[ "$(note_body "$kept_id")" = "Changed again." ] || fail "a failed restore changed the note: $(note_body "$kept_id")"
pass "a truncated backup failed in one transaction: the note is unchanged, a safety copy was made"

for _ in 1 2 3; do "$A" core backup >/dev/null || fail "core backup failed"; done
"$A" core backups --json > "$T/backups.json" || fail "core backups failed"
[ "$(py 'sum(1 for b in d["backups"] if b["name"].startswith("manual-"))' < "$T/backups.json")" = 3 ] \
  && [ ! -e "$backups/$first" ] && [ -e "$backups/$safety" ] \
  || fail "retention didn't keep the last 3 on-demand backups and the safety copies: $(cat "$T/backups.json")"
[ "$(py 'd["last"]["ok"]' < "$T/backups.json")" = True ] || fail "the last run isn't ok: $(cat "$T/backups.json")"
pass "Back Up Now kept its last 3; the safety copies stay"
