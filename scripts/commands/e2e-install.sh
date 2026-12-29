#!/usr/bin/env bash
# Core on a server, end to end: `ak core deploy` over ssh to a bare Ubuntu with systemd (a Docker
# container), then reboot, repair, update, broken updates, uninstall, and data from another Core.
#
#   ak e2e-install
#
# Needs Docker and nothing else running; everything it makes is removed afterwards, but for the
# build caches of `ak core package`. The first run builds Core for Linux and takes a while.
# shellcheck disable=SC2016 # the quoted scripts expand on the server
# shellcheck source=../lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
[[ "${1:-}" =~ ^(-h|--help|help)$ ]] && { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
cd "$ROOT" || exit 1
require docker "install Docker Desktop"
# shellcheck source=e2e-install/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/e2e-install/lib.sh"

T="$(mktemp -d)"; box="ainkrad-box-$$"; pg17="ainkrad-pg17-$$"; net="ainkrad-net-$$"; image="ainkrad-box-$$"
trap cleanup EXIT

step "build the package, and the same code as another build to update to"
package="$(scripts/commands/core-package.sh)" || die "no package"
next="$(CORE_PACKAGE_AS="e2e-next-$$" scripts/commands/core-package.sh)" || die "no second package"

step "1. a bare server; a dry run changes nothing"
start_box
says "would  install postgresql and caddy" deploy --domain core.test --internal-tls --dry-run
on test ! -e /opt/ainkrad/bin || fail "the dry run made /opt/ainkrad/bin"
on test ! -e /usr/bin/caddy || fail "the dry run installed Caddy"
pass "only a plan"

step "2. ak core deploy installs it, over HTTPS, and ends with a pair code"
refuses "isn't a domain" deploy --domain "https://core.test"
deploy --domain core.test --internal-tls > "$T/install.out" 2>&1 || fail "the install failed: $(cat "$T/install.out")"
code="$(grep -oE '\b[0-9A-Z]{4}-[0-9A-Z]{4}\b' "$T/install.out" | head -1)"
[ -n "$code" ] || fail "no pair code: $(cat "$T/install.out")"
grep -q "APP_KEY=\|base64:" "$T/install.out" && fail "the install printed the key"
key="$(key_now)"
[ "$(on stat -c '%a %U' /var/lib/ainkrad/.env)" = "600 ainkrad" ] || fail ".env isn't private"
[ -z "$(sh_ 'ls -d /home/admin/.ainkrad-deploy.* 2>/dev/null || true')" ] || fail "deploy left its folder"
sh_ 'ps -o user= -C ainkrad-core' | grep -qx ainkrad || fail "Core doesn't run as its user"
sh_ 'ss -ltnH "sport = :7420"' | grep -q '127.0.0.1:7420' || fail "Core listens beyond this server"
# pgvector: the install adds the extension as Postgres's superuser, then Core's own role makes its table.
vectors() { [ "$(on runuser -u postgres -- psql -tAc "select count(*) from pg_extension e, pg_tables t where e.extname = 'vector' and t.tablename = 'brain_meaning'" ainkrad)" = 1 ]; }
until_ 30 vectors || fail "no pgvector table for the Brain: $(on journalctl -u ainkrad-core --no-pager -n 20)"
pass "$(tail -n +1 "$T/install.out" | grep 'is up at')"

step "3. pair, store a password, and use the live connections through Caddy"
pair_cli https://core.test "$code"
sh_ "echo 's3cret one' | ainkrad host add me@web.example.com --name web --password >/dev/null"
says "1" hosts
# An event stream arrives as it happens: the stream is open before the event.
sh_ 'token=$(python3 -c "import json; print(json.load(open(\"/root/.config/ainkrad/cli.json\"))[\"token\"])")
  timeout 20 curl -sN -H "authorization: Bearer $token" https://core.test/api/events/stream > /tmp/stream & sleep 2
  ainkrad host add me@db.example.com --name db >/dev/null; sleep 2; grep -q host /tmp/stream; kill %1' || fail "no event through Caddy in 2 s"
# The machine link is a WebSocket.
machine="$(on ainkrad machine add | grep -oE '[0-9A-Z]{4}-[0-9A-Z]{4}' | head -1)"
on ainkrad machine join https://core.test --code "$machine" --name box --no-service >/dev/null || fail "join failed"
sh_ 'systemd-run -q --unit machine --setenv HOME=/root /usr/local/bin/ainkrad machine run'
until_ 60 bash -c "docker exec $box ainkrad machines | grep -q online" || fail "the machine isn't online through Caddy"
sh_ 'systemctl stop machine'
pass "paired; an event stream and a machine's WebSocket work"

step "4. status names the build"
commit="$(head_commit)"
says "($commit)" on ainkrad core status
says "running, starts at boot" on ainkrad core status
says "($commit)" on ainkrad status
refuses "need root" docker exec -u admin "$box" ainkrad core pair
pass "$commit"

step "5. a reboot: Core comes back by itself"
docker restart "$box" >/dev/null; booted
until_ 60 health || fail "Core didn't come back after a reboot"
[ "$(hosts)" = 2 ] || fail "hosts are missing after the reboot"
pass "up again with its data"

step "6. install again: a repair, with the same key; another site in Caddy is left alone"
sh_ 'printf "\nother.test {\n\ttls internal\n\trespond \"other\"\n}\n" >> /etc/caddy/Caddyfile
  rm /etc/systemd/system/ainkrad-core.service /etc/caddy/ainkrad-core.caddy; systemctl daemon-reload; systemctl stop caddy'
sh_ 'cat > /root/core.tar.gz' < "$package"
says "its key untouched" on ainkrad core install --from /root/core.tar.gz --internal-tls
[ "$(key_now)" = "$key" ] || fail "the key changed"
[ "$(hosts)" = 2 ] || fail "hosts are missing after the repair"
[ "$(on curl -s https://other.test)" = other ] || fail "the other site is gone"
refuses "To move to it" sh_ "cat > /root/next.tar.gz && ainkrad core install --from /root/next.tar.gz" < "$next"
refuses "with its own key" on ainkrad core install --key-file /dev/null
pass "repaired; the key and the data are the same"

step "7. update to another build"
sh_ 'cp /root/next.tar.gz /root/bad.tar.gz && mkdir -p /root/bad && tar -xzf /root/next.tar.gz -C /root/bad && echo x >> /root/bad/ainkrad-core'
refuses "doesn't match its SHA256SUMS" on ainkrad core update --from /root/bad
says "manual-" on ainkrad core update --from /root/next.tar.gz
says "(e2e-next-$$)" on ainkrad core status
says "already" on ainkrad core update --from /root/next.tar.gz
[ "$(key_now)" = "$key" ] && [ "$(hosts)" = 2 ] || fail "the update changed the key or the data"
says "Core is 0.0.0 ($commit) now" deploy
says "is up at" deploy --domain core.test --internal-tls
pass "backed up, swapped, checked; and back again with ak core deploy"

step "8. an update that doesn't start puts the old Core back"
broken_package broken
refuses "no migration had run" on ainkrad core update --from /root/broken.tar.gz
says "($commit)" on ainkrad core status
[ "$(hosts)" = 2 ] || fail "hosts are missing"
pass "back on the build before"

step "9. one that migrated first says it isn't a full rollback, and the backup it names restores"
had="$(migrations)"
broken_package migrated migrates
on ainkrad core update --from /root/migrated.tar.gz > "$T/migrated.out" 2>&1 && fail "the broken update went through"
grep -q "This isn't a full rollback: 1 of the new version's migrations had already run" "$T/migrated.out" ||
  fail "it didn't say so: $(cat "$T/migrated.out")"
health >/dev/null || fail "the old Core isn't back"
[ "$(migrations)" = $((had + 1)) ] || fail "the test's migration didn't run"
saved="$(grep -oE 'core restore /[^ ]+\.dump' "$T/migrated.out" | cut -d' ' -f3)"
on ainkrad core restore "$saved" --yes > "$T/restore.out" 2>&1 || fail "the restore failed: $(cat "$T/restore.out")"
[ "$(migrations)" = "$had" ] && [ "$(hosts)" = 2 ] || fail "the database isn't as it was"
# Dropping the database's schema dropped pgvector with it; the restore put it back, and Core its table.
until_ 30 vectors || fail "pgvector didn't come back after the restore"
pass "restored from $saved"

step "10. uninstall keeps the data; a new install finds it"
on ainkrad core uninstall >/dev/null || fail "uninstall failed"
on test ! -e /opt/ainkrad || fail "/opt/ainkrad is still there"
sh_ 'systemctl is-active -q ainkrad-core' && fail "Core still runs"
[ "$(on curl -s https://other.test)" = other ] || fail "uninstall broke the other site"
sh_ '! grep -q ainkrad /etc/caddy/Caddyfile' || fail "Core's line is still in the Caddyfile"
says "back up the data that is here" on ainkrad core install --from /root/core.tar.gz --internal-tls
[ "$(key_now)" = "$key" ] && [ "$(hosts)" = 2 ] || fail "the new install lost the key or the data"
on ainkrad core key:check >/dev/null || fail "the password doesn't open any more"
pass "same key, same hosts"

step "11. move another Core's data in: a Postgres 17 dump, then its key"
make_old_core
on ainkrad core restore /root/old.dump --yes > "$T/moved.out" 2>&1 || fail "the restore failed: $(cat "$T/moved.out")"
grep -q "1 can't be read with this Core's key" "$T/moved.out" || fail "it didn't notice the other key: $(cat "$T/moved.out")"
refuses "can't be read" on ainkrad core key:check
sh_ 'printf "APP_KEY=base64:%s\n" "$(head -c 32 /dev/urandom | base64)" > /root/wrong.env'
refuses "Core keeps the key it had" on ainkrad core key:import /root/wrong.env
[ "$(key_now)" = "$key" ] || fail "a wrong key was kept"
grep '^APP_KEY=' <(on cat /root/old.env) | on ainkrad core key:import - > "$T/import.out" 2>&1 || fail "the import failed: $(cat "$T/import.out")"
grep -q "base64:" "$T/import.out" && fail "the import printed a key"
on ainkrad core key:check >/dev/null || fail "the old password doesn't open"
sh_ 'mkdir -p /root/.config/ainkrad && cp /root/old/cli.json /root/.config/ainkrad/cli.json && sed -i "s|http://127.0.0.1:7421|https://core.test|" /root/.config/ainkrad/cli.json'
says "old-host" on ainkrad hosts
pass "the old Core's host and password work here, and so does its paired CLI"

step "12. purge needs its words; then install over a database Postgres's superuser restored"
refuses "Nothing was changed" sh_ 'echo yes | ainkrad core uninstall --purge'
sh_ 'echo "delete everything" | ainkrad core uninstall --purge' >/dev/null || fail "the purge failed"
sh_ '! id ainkrad && ! test -e /var/lib/ainkrad' >/dev/null 2>&1 || fail "the purge left things behind"
sh_ 'cp /root/old.dump /tmp/ && chmod 644 /tmp/old.dump && cd / && runuser -u postgres -- createdb ainkrad && runuser -u postgres -- pg_restore --no-owner -d ainkrad /tmp/old.dump'
refuses "Run this again with that Core's key" on ainkrad core install --domain core.test --from /root/core.tar.gz --internal-tls
on test ! -e /var/lib/ainkrad/.env || fail "a new key was kept over the old data"
says "is up at" on ainkrad core install --domain core.test --from /root/core.tar.gz --internal-tls --key-file /root/old.env
on ainkrad core key:check >/dev/null || fail "the old password doesn't open"
says "old-host" on ainkrad hosts
# Owned by Core's role now: its own restore, which drops the schema, works.
on ainkrad core backup >/dev/null 2>&1 || on env AINKRAD_CLI_CONFIG=/none ainkrad core backup >/dev/null || fail "no backup"
newest="$(sh_ 'ls -t /var/lib/ainkrad/storage/backups/manual-* | head -1')"
on ainkrad core restore "$newest" --yes >/dev/null 2>&1 || fail "Core can't restore over the adopted database"
pass "adopted with its key"

ok "Core installs, survives, updates and moves on a server"
