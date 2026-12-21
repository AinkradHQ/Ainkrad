#!/bin/sh
# Stands in for pg_dump in tests: writes its arguments, then the password it got, where the dump
# would go.
out=""
prev=""
for arg in "$@"; do
  [ "$prev" = "--file" ] && out="$arg"
  prev="$arg"
done
printf '%s\n' "$@" > "$out"
printf 'PGPASSWORD=%s\n' "${PGPASSWORD-}" >> "$out"
