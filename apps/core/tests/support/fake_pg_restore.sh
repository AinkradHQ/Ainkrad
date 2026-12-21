#!/bin/sh
# Stands in for pg_restore in tests: any file is a backup; its SQL is one statement.
[ "$1" = --list ] && exit 0
echo 'SELECT 1;'
