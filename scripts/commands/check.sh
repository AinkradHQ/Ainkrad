#!/usr/bin/env bash
# Enforce the layout rule: apps depend on packages, never on another app,
# and packages never depend on any app.
#
#   scripts/run.sh check
#
# Reads local path dependencies in Cargo.toml, Package.swift, project.yml and package.json.
# shellcheck source=../lib/common.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
[[ "${1:-}" =~ ^(-h|--help|help)$ ]] && { sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
cd "$ROOT" || exit 1
root="$(pwd -P)"

# ponytail: catches path/file:/link: deps only; a pnpm "workspace:" dep on an app's
# package name is not caught — add a name lookup if apps ever publish package names.
step "Checking the dependency rule"
bad=0; checked=0
while IFS= read -r manifest; do
  here="$(dirname "$manifest")"
  case "$here" in
    apps/*)     owner="$(echo "$here" | cut -d/ -f1-2)" ;;   # apps/<name> may use itself
    packages/*) owner="packages" ;;                         # packages may not use any app
  esac
  checked=$((checked + 1))
  while IFS= read -r dep; do
    target="$(cd "$here/$dep" 2>/dev/null && pwd -P)" || continue
    rel="${target#"$root"/}"
    if [[ "$rel" == apps/* ]]; then
      dep_app="$(echo "$rel" | cut -d/ -f1-2)"
      if [ "$dep_app" != "$owner" ]; then
        miss "$manifest depends on $dep_app"
        bad=1
      fi
    fi
  done < <(grep -oE '(path[[:space:]]*[=:][[:space:]]*"?[^",)[:space:]]+|"(file|link):[^"]+)' "$manifest" \
             | sed -E 's/^path[[:space:]]*[=:][[:space:]]*"?//; s/^"(file|link)://')
done < <(find apps packages -type f \( -name Cargo.toml -o -name Package.swift -o -name project.yml -o -name package.json \) \
           -not -path '*/node_modules/*' -not -path '*/target/*' -not -path '*/.build/*' 2>/dev/null)

[ "$bad" = 0 ] || die "move code that two apps share into packages/, then depend on that"
ok "rule holds ($checked manifests checked)"
