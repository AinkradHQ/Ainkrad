#!/usr/bin/env bash
# Print the CI matrix as JSON: the parts to lint and test, and the runner each needs.
#
#   ak ci-matrix [base-sha]
#
# With a base sha, only parts changed since it. A change outside apps/ (packages,
# scripts, root config) checks every part, since apps build on those.
# shellcheck source=../lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
[[ "${1:-}" =~ ^(-h|--help|help)$ ]] && { sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
cd "$ROOT" || exit 1

base="${1:-}"
selected="$(parts)"

if [ -n "$base" ] && ! [[ "$base" =~ ^0+$ ]] && git cat-file -e "$base" 2>/dev/null; then
  changed="$(git diff --name-only "$base" HEAD)"
  if ! echo "$changed" | grep -vE '^apps/' | grep -q .; then   # only apps/ changed (or nothing)
    selected="$(for p in $selected; do echo "$changed" | grep -q "^$p/" && echo "$p"; done || true)"
  fi
fi

# Each Linux part gets its own job. Swift parts need macOS, and GitHub's hosted Macs are scarce (a job left waiting is
# cancelled after a while), so they share one job: one Mac per run, not one per part.
printf '['; sep=''; swift=''; swift_kind='swift-lib'
for p in $selected; do
  kind="$(kind_of "$p")"
  case "$kind" in
    swift) swift="${swift:+$swift }$p"; swift_kind=swift ;;
    swift-lib) swift="${swift:+$swift }$p" ;;
    *) printf '%s{"dir":"%s","kind":"%s","os":"ubuntu-latest"}' "$sep" "$p" "$kind"; sep=',' ;;
  esac
done
# `kind` is swift when an app is among them (it needs XcodeGen), swift-lib otherwise.
[ -n "$swift" ] && printf '%s{"dir":"%s","kind":"%s","os":"macos-latest"}' "$sep" "$swift" "$swift_kind"
printf ']\n'
