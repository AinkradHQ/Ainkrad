#!/usr/bin/env bash
# Put the last commit's Core on a Linux server over ssh: installs it, or updates it.
#
#   ak core deploy <ssh-host> --domain core.example.com   install it, or repair the install
#   ak core deploy <ssh-host>                             update it: backup, swap, check
#   ak core deploy <ssh-host> --dry-run                   only say what it would do
#
# <ssh-host> is anything `ssh` takes; its user needs sudo. Core is built here in Docker
# (`ak core package`), so no published release is involved. Other options go to
# `ainkrad core install` or `update` on the server; see ainkrad core install --help.
# shellcheck source=../lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
[[ "${1:-}" =~ ^(-h|--help|help)$ ]] && { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
host="${1:-}"
{ [ -n "$host" ] && [[ "$host" != -* ]]; } || die "which server? ak core deploy <ssh-host> --domain core.example.com"
shift

step "look at $host"
# One round trip: its system, its processor, and whether Core is there.
seen="$(ssh "$host" 'uname -sm; test -e /etc/systemd/system/ainkrad-core.service && echo installed || true')" ||
  die "couldn't reach $host over ssh"
case "$seen" in
  "Linux aarch64"*) arch=arm64 ;;
  "Linux x86_64"*) arch=x64 ;;
  *) die "$host is $(head -1 <<<"$seen"): Core runs on Linux, on arm64 or x64" ;;
esac
# With --domain it is always an install: running that again is how one that stopped is finished.
if [[ "$seen" == *installed && " $*" != *" --domain"* ]]; then verb=update; else verb=install; fi
info "Linux $arch; this will $verb Core"

package="$("$ROOT/scripts/commands/core-package.sh" "$arch")"

step "copy it to $host"
folder="$(ssh "$host" 'mktemp -d "$HOME/.ainkrad-deploy.XXXXXX"')" || die "couldn't make a folder on $host"
[[ "$folder" =~ ^/[A-Za-z0-9._/-]+$ ]] || die "$host gave an odd folder: $folder"
trap 'ssh "$host" "rm -rf $folder" || true' EXIT
# shellcheck disable=SC2029 # the folder of now
ssh "$host" "cat > $folder/core.tar.gz" < "$package" || die "couldn't copy the package"

step "$verb Core on $host"
# Typed into the server's shell, whatever that is: only plain words go.
for option in "$@"; do
  [[ "$option" =~ ^[A-Za-z0-9._/:@=,+-]+$ ]] || die "can't pass '$option' to the server: only letters, digits and . _ / : @ = , + - are allowed"
done
options=''; [ $# -eq 0 ] || options=" $*"
tty=''; is_tty && tty=-t   # for sudo's password
# shellcheck disable=SC2086,SC2029 # tty is a flag or nothing; the rest expands here on purpose
ssh $tty "$host" "cd $folder && tar -xzf core.tar.gz ainkrad && sudo ./ainkrad core $verb --from $folder/core.tar.gz$options" ||
  die "the $verb didn't finish; the lines above say why"
