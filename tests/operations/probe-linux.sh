#!/usr/bin/env bash
# Disposable arm64 guest only. No public port or production connection.
set -euo pipefail
test "$(id -u)" -ne 0
test "$(uname -m)" = aarch64
umask 077
work=$(mktemp -d)
export HOME="$work" PGHOST="$work" PGDATABASE=postgres
export DATABASE_URL="host=$work dbname=postgres"
for binary in shikigami shikigami-server shikigami-worker shikigami-scheduler shikigami-migrate; do
  "$binary" --version
done
initdb --version
initdb -D "$work/db" -A trust --no-locale -E UTF8 >/dev/null
pg_ctl -D "$work/db" -l "$work/log" -w -o "-k $work -h ''" start
trap 'pg_ctl -D "$work/db" -w -m fast stop' EXIT
for verb in up verify verify-schema up; do
  shikigami-migrate "$verb" >"$work/$verb"
done
echo 'PASS native aarch64 Linux role startup and PostgreSQL migration verification'
