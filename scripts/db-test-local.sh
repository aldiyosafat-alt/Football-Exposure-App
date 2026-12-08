#!/usr/bin/env bash
# Tes database tanpa Docker: Postgres sementara + stub Supabase, lalu
# migrasi -> seed -> semua file pgTAP di supabase/tests.
#
# Butuh: Postgres 15+ (initdb, pg_ctl, psql) dan ekstensi pgTAP.
#   Ubuntu: sudo apt-get install postgresql postgresql-16-pgtap
# Kalau punya Docker, pakai cara resmi aja: npx supabase test db
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${PGTEST_PORT:-54329}"

if command -v initdb >/dev/null 2>&1; then
  PGBIN="$(dirname "$(command -v initdb)")"
else
  PGBIN="$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -1)"
fi
[ -x "$PGBIN/initdb" ] || { echo "initdb nggak ketemu. Install Postgres dulu." >&2; exit 1; }

WORK="$(mktemp -d)"
# Postgres nolak jalan sebagai root
if [ "$(id -u)" = "0" ]; then
  chown -R postgres:postgres "$WORK"
  AS_PG=(runuser -u postgres --)
else
  AS_PG=()
fi

cleanup() {
  "${AS_PG[@]}" "$PGBIN/pg_ctl" -D "$WORK/data" -m immediate stop >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

"${AS_PG[@]}" "$PGBIN/initdb" -D "$WORK/data" -U postgres --auth=trust >/dev/null
"${AS_PG[@]}" "$PGBIN/pg_ctl" -D "$WORK/data" -l "$WORK/pg.log" -w \
  -o "-p $PORT -k $WORK -c listen_addresses=''" start >/dev/null

PSQL=("$PGBIN/psql" -h "$WORK" -p "$PORT" -U postgres -d postgres -v ON_ERROR_STOP=1 -q -X)

"${PSQL[@]}" -c 'alter database postgres set search_path = "$user", public, extensions' >/dev/null
"${PSQL[@]}" -f "$ROOT/scripts/supabase-stubs.sql" >/dev/null

for f in "$ROOT"/supabase/migrations/*.sql; do
  echo "migrate  $(basename "$f")"
  "${PSQL[@]}" -f "$f" >/dev/null
done

echo "seed     seed.sql"
"${PSQL[@]}" -f "$ROOT/supabase/seed.sql" >/dev/null

status=0
while IFS= read -r t; do
  echo "test     ${t#"$ROOT"/}"
  out="$("${PSQL[@]}" -t -A -f "$t" 2>&1)" || { echo "$out"; status=1; continue; }
  echo "$out" | grep -E '^(not ok|# )' || true
  if echo "$out" | grep -qE '^not ok|# Looks like'; then
    status=1
  else
    echo "         $(echo "$out" | grep -c '^ok') ok"
  fi
done < <(find "$ROOT/supabase/tests" -name '*.sql' | sort)

if [ "$status" = 0 ]; then echo "SEMUA LULUS"; else echo "ADA YANG GAGAL"; fi
exit "$status"
