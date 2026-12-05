#!/usr/bin/env bash
# ak: the command for working in this repository. It runs scripts/run.sh of the checkout you are
# in, from any folder inside it (worktrees too).
#
#   ./ak setup     first time: checks this computer, fixes what is missing, puts ak on your PATH
#   ak             every command
#   ak dev core    run an app
set -euo pipefail
root="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "ak: run it inside an Ainkrad checkout" >&2; exit 1; }
[ -x "$root/scripts/run.sh" ] || { echo "ak: $root is not an Ainkrad checkout" >&2; exit 1; }
exec "$root/scripts/run.sh" "$@"
