#!/usr/bin/env bash
# Builds an empty database from the migrations and runs every test in
# tests/remote against it. Exits 1 if anything fails. Used on every pull
# request (.github/workflows/tests.yml), and works on any plain Postgres:
#
#   PGHOST=localhost PGUSER=postgres supabase/tests/run_all.sh [test files]
#
# Never point it at Supabase: it drops and recreates the database "signup_test".
set -euo pipefail
cd "$(dirname "$0")/../.."
export PGOPTIONS='-c client_min_messages=warning'
db=signup_test

psql -qX -v ON_ERROR_STOP=1 -d postgres -c "drop database if exists $db" -c "create database $db"
psql -qX -v ON_ERROR_STOP=1 -d "$db" -f supabase/tests/local/auth_stub.sql
for m in supabase/migrations/*.sql; do
  psql -qX -v ON_ERROR_STOP=1 -1 -d "$db" -f "$m" >/dev/null || { echo "Migration failed: $m"; exit 1; }
done

if [ $# -eq 0 ]; then set -- supabase/tests/remote/*.sql; fi
failed=0
for f in "$@"; do
  # Every file ends in an error on purpose, which rolls it back. The error
  # text carries the results. No results means the file broke halfway.
  out=$(psql -qX -d "$db" -f "$f" 2>&1 || true)
  printf '%s' "$out" | node supabase/tests/check_results.mjs "$(basename "$f")" || failed=1
done
exit $failed
