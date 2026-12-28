#!/usr/bin/env bash
# Print a release's description, from .github/release/body.md: the icon, what's new, how to get it.
#
#   ak release-notes <tag> [--changes]
#
# What's new lists the features and fixes merged since the release before, from their pull
# requests' titles; the first release says .github/release/first.md. --changes prints only that
# list: the notes the Mac app's What's New and the signed manifest carry. Needs gh, signed in.
# shellcheck source=../lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
[[ "${1:-}" =~ ^(-h|--help|help|)$ ]] && { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
cd "$ROOT" || exit 1

tag="$1"
repo="${GITHUB_REPOSITORY:-$(gh repo view --json nameWithOwner --jq .nameWithOwner)}"

# The newest published release that isn't this one.
previous="$(gh release list --repo "$repo" --exclude-drafts --limit 20 --json tagName --jq '.[].tagName' |
  grep -vxF "$tag" | head -1 || true)"

# "* feat(mac): show updates by @who in https://…/pull/149" → "- Show updates ([#149](https://…/pull/149))",
# under New (feat) or Improved and fixed (fix, perf); the rest (chore, ci, docs, refactor, test) is left out.
changes() {
  gh api "repos/$repo/releases/generate-notes" -f tag_name="$tag" -f previous_tag_name="$previous" --jq .body |
    awk '
      /^\* / {
        line = substr($0, 3); url = line; sub(/.* in /, "", url); sub(/ by @[^ ]+ in .*$/, "", line)
        type = line; sub(/[(!:].*/, "", type); sub(/^[a-z]+(\([^)]*\))?!?: */, "", line)
        number = url; sub(/.*\//, "", number)
        item = "- " toupper(substr(line, 1, 1)) substr(line, 2) " ([#" number "](" url "))"
        if (type == "feat") new = new item "\n"; else if (type == "fix" || type == "perf") fixed = fixed item "\n"
      }
      END {
        if (new != "") printf "**New**\n\n%s\n", new
        if (fixed != "") printf "**Improved and fixed**\n\n%s\n", fixed
        if (new == "" && fixed == "") print "Behind-the-scenes improvements."
      }'
}

if [ -n "$previous" ]; then list="$(changes)"; else list="$(cat .github/release/first.md)"; fi
[ "${2:-}" = "--changes" ] && { printf '%s\n' "$list"; exit 0; }

version="${tag#v}"
body="$(cat .github/release/body.md)"
body="${body//\{\{REPO\}\}/$repo}"
body="${body//\{\{TAG\}\}/$tag}"
body="${body//\{\{VERSION\}\}/$version}"
printf '%s\n' "${body//\{\{CHANGES\}\}/$list}"
