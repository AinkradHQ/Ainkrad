# shellcheck shell=bash disable=SC2154,SC2016 # the variables are e2e-install.sh's; the quoted scripts expand on the server
# e2e-install's helpers: the throwaway server (systemd as PID 1, sshd, a sudo user), the other
# Core its data comes from, and the builds it is updated to.

fail() {
  miss "$*"
  hint "--- the server's Core, last lines"
  docker exec "$box" journalctl -u ainkrad-core -n 20 --no-pager -o cat 2>/dev/null
  exit 1
}
pass() { ok "$*"; }
# until_ <seconds> <command…>
until_() {
  local tries="$1"; shift
  for _ in $(seq 1 "$tries"); do "$@" >/dev/null 2>&1 && return 0; sleep 1; done
  return 1
}
cleanup() {
  docker rm -f -v "$box" "$pg17" >/dev/null 2>&1
  docker network rm "$net" >/dev/null 2>&1
  docker image rm "$image" >/dev/null 2>&1
  rm -rf "$T" "$ROOT"/.dev/packages/ainkrad-core-e2e-*
}

# on <command…>: as root on the server. sh_ <script>: a shell script there.
on() { docker exec -i "$box" "$@"; }
sh_() { on bash -euo pipefail -c "umask 022; $1"; }
# says <text> <command…>: the command succeeds and prints the text; refuses: it fails and does.
says() {
  local text="$1" out; shift
  out="$("$@" 2>&1)" || fail "$* failed: $out"
  grep -qF -- "$text" <<<"$out" || fail "$* didn't say '$text': $out"
}
refuses() {
  local text="$1" out; shift
  out="$("$@" 2>&1)" && fail "$* went through: $out"
  grep -qF -- "$text" <<<"$out" || fail "$* didn't say '$text': $out"
}

# A bare Ubuntu server: nothing of Core's, Postgres's or Caddy's is there.
start_box() {
  docker build -q -t "$image" - >/dev/null <<'DOCKER' || fail "couldn't build the server's image"
FROM ubuntu:26.04
RUN apt-get update -q && apt-get install -yq --no-install-recommends systemd systemd-sysv dbus sudo openssh-server iproute2 curl python3 git \
  && useradd -m -s /bin/bash admin && echo 'admin ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/admin \
  && systemctl mask systemd-resolved systemd-networkd systemd-timesyncd
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
DOCKER
  docker network create "$net" >/dev/null
  # A port of our own choice: one Docker picks changes when the server restarts.
  local port; port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
  docker run -d --name "$box" --network "$net" --privileged --cgroupns private --cpus 2 --tmpfs /run --tmpfs /tmp \
    --add-host core.test:127.0.0.1 --add-host other.test:127.0.0.1 -p "127.0.0.1:$port:22" "$image" >/dev/null
  booted
  # `ak core deploy` reaches it through a real ssh, with a key and a config of this run only.
  ssh-keygen -q -t ed25519 -N '' -f "$T/key"
  sh_ 'install -d -m 700 -o admin -g admin /home/admin/.ssh && cat > /home/admin/.ssh/authorized_keys && chown admin /home/admin/.ssh/authorized_keys' < "$T/key.pub"
  mkdir -p "$T/bin"
  printf '#!/bin/sh\nexec %s -F none -p %s -i %s -o UserKnownHostsFile=%s -o StrictHostKeyChecking=accept-new -o IdentitiesOnly=yes "$@"\n' \
    "$(command -v ssh)" "$port" "$T/key" "$T/known_hosts" > "$T/bin/ssh"
  chmod +x "$T/bin/ssh"
}
booted() {
  # "degraded" is a booted system too: a container lacks some hardware units.
  until_ 60 bash -c "docker exec $box systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded'" ||
    fail "the server didn't boot: $(docker logs "$box" 2>&1 | tail -5)"
}
deploy() { PATH="$T/bin:$PATH" "$ROOT/scripts/run.sh" core deploy admin@127.0.0.1 "$@"; }

health() { on curl -sf https://core.test/api/health; }
key_now() { on grep '^APP_KEY=' /var/lib/ainkrad/.env | sha256sum; }
migrations() { on runuser -u postgres -- psql -tAc 'select count(*) from migrations' ainkrad; }
# hosts: how many hosts Core lists to the paired CLI on the server.
hosts() { on ainkrad hosts --json | python3 -c 'import json, sys; print(len(json.load(sys.stdin)))'; }
# pair_cli <url> <code>: pairs root's CLI on the server.
pair_cli() { on ainkrad connect "$1" --code "$2" --name e2e >/dev/null || fail "connect to $1 failed"; }

# broken_package <name> [migrates]: a Core that says its version and does nothing else right; with
# `migrates`, its migration goes through first.
broken_package() {
  local dir="$T/$1"; mkdir -p "$dir"
  {
    printf '#!/bin/sh\n[ "$1" = --version ] && { echo "ainkrad-core 9.9.9 (%s)"; exit 0; }\n' "$1"
    [ -z "${2:-}" ] || printf '%s\n' '[ "$1" = migrate ] && exec psql -q -h /var/run/postgresql ainkrad -c "create table from_the_future (id int); insert into migrations (migration, batch) values ('"'2099_from_the_future'"', 99)"'
    printf 'echo "this build is broken" >&2; exit 1\n'
  } > "$dir/ainkrad-core"
  (cd "$dir" && shasum -a 256 ainkrad-core > SHA256SUMS && COPYFILE_DISABLE=1 tar -czf - SHA256SUMS ainkrad-core) |
    sh_ "cat > /root/$1.tar.gz"
}

# Another Core, as `ak dev` runs one: Postgres 17, the superuser, its own APP_KEY. It holds one
# host with a password. Leaves /root/old.dump and /root/old.env on the server.
make_old_core() {
  docker run -d --name "$pg17" --network "$net" -e POSTGRES_HOST_AUTH_METHOD=trust postgres:17 >/dev/null
  until_ 60 docker exec "$pg17" psql -h 127.0.0.1 -U postgres -c 'create database old' || fail "Postgres 17 didn't start"
  sh_ "install -d -m 700 /root/old && cd /root/old && umask 077
    printf 'APP_ENV=local\nAPP_KEY=base64:%s\nAPP_URL=http://127.0.0.1:7421\nDATABASE_URL=postgres://postgres@$pg17/old\nSERVER_PORT=7421\nCORE_DISCOVERABLE=false\nBACKUP_HOUR=99\n' \
      \"\$(head -c 32 /dev/urandom | base64)\" > .env && cp .env /root/old.env
    systemd-run -q --unit old-core -p WorkingDirectory=/root/old /opt/ainkrad/bin/ainkrad-core serve"
  until_ 60 on curl -sf http://127.0.0.1:7421/api/health || fail "the other Core didn't start"
  local code; code="$(sh_ 'cd /root/old && /opt/ainkrad/bin/ainkrad-core pair' 2>/dev/null | head -1)"
  sh_ "export AINKRAD_CLI_CONFIG=/root/old/cli.json
    ainkrad connect http://127.0.0.1:7421 --code $code --name old >/dev/null
    echo 'correct horse' | ainkrad host add deploy@old.example.com --name old-host --password >/dev/null
    systemctl stop old-core"
  docker exec "$pg17" pg_dump -U postgres --format=custom --no-owner old | sh_ 'cat > /root/old.dump'
}
