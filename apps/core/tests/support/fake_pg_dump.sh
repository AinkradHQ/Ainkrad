#!/bin/sh
# Stands in for pg_dump in tests: writes its arguments where the dump would go.
out=""
prev=""
for arg in "$@"; do
  [ "$prev" = "--file" ] && out="$arg"
  prev="$arg"
done
printf '%s\n' "$@" > "$out"
