#!/usr/bin/env bash
# Full logical backup of the production Supabase database (project ktzvzossoyyfvexkgagm).
#
# Writes to $1 (default backup/db):
#   db-full-<DATE>.dump           pg_dump custom format, schema + data (public, auth, storage). Restore with pg_restore.
#   schema-live-<DATE>.sql.gz     schema-only SQL of the LIVE database (same schemas), human readable
#   data-public-<DATE>.sql.gz     data-only SQL of the public schema, human readable
#   rowcounts-<DATE>.tsv          row count per public table (+ auth.users), taken at backup time
#   manifest-<DATE>.json          non-secret metadata (versions, project ref, file list)
#   SHA256SUMS                    checksums of every file above
#
# Requires: SUPABASE_DB_URL (Supabase SESSION POOLER connection string, port 5432). Never echoed.
# Fails (non-zero) on any error, empty output, or failed verification.
set -euo pipefail

: "${SUPABASE_DB_URL:?SUPABASE_DB_URL is required (Supabase session pooler connection string)}"
EXPECTED_REF="${SUPABASE_PROJECT_REF:-ktzvzossoyyfvexkgagm}"
OUT_DIR="${1:-backup/db}"
DATE="${BACKUP_DATE:-$(date -u +%F)}"
SCHEMAS=(public auth storage)
MIN_BYTES=500

die() { echo "::error::$*" >&2; exit 1; }

# ---- 1. Sanity-check the connection string without printing it -------------------------
case "$SUPABASE_DB_URL" in postgres://*|postgresql://*) ;; *) die "SUPABASE_DB_URL must start with postgresql://" ;; esac
db_user=$(printf '%s' "$SUPABASE_DB_URL" | sed -E 's#^[a-z]+://([^:@/]+).*#\1#')
db_host=$(printf '%s' "$SUPABASE_DB_URL" | sed -E 's#^[a-z]+://[^@]*@([^:/?]+).*#\1#')
db_port=$(printf '%s' "$SUPABASE_DB_URL" | sed -nE 's#^[a-z]+://[^@]*@[^:/?]+:([0-9]+).*#\1#p')
db_port="${db_port:-5432}"
echo "Backup target: host=${db_host} port=${db_port} user=${db_user}"
if [ "${ALLOW_NON_SUPABASE_HOST:-0}" != "1" ]; then
  case "$db_host" in
    db.*.supabase.co) die "SUPABASE_DB_URL uses the direct connection (${db_host}), which is IPv6-only and unreachable from GitHub runners. Use the Session pooler string (host *.pooler.supabase.com, port 5432)." ;;
  esac
  [ "$db_port" != "6543" ] || die "SUPABASE_DB_URL uses port 6543 (transaction pooler). pg_dump needs the Session pooler on port 5432."
  [ "$db_user" = "postgres.${EXPECTED_REF}" ] || die "SUPABASE_DB_URL user is '${db_user}', expected 'postgres.${EXPECTED_REF}'. It must point at the production project ${EXPECTED_REF}."
fi

command -v pg_dump >/dev/null && command -v psql >/dev/null && command -v pg_restore >/dev/null || die "PostgreSQL client tools (pg_dump, psql, pg_restore) are required"

# ---- 2. Version check: pg_dump must be >= server major ---------------------------------
server_major=$(psql "$SUPABASE_DB_URL" -v ON_ERROR_STOP=1 -Atc "select current_setting('server_version_num')::int / 10000" 2>/dev/null) \
  || die "Could not connect to the database with SUPABASE_DB_URL (wrong password, wrong host, or project paused?)"
client_major=$(pg_dump --version | sed -E 's/^pg_dump \(PostgreSQL\) ([0-9]+).*/\1/')
[ "$client_major" -ge "$server_major" ] || die "pg_dump major version ${client_major} is older than server major ${server_major}"
echo "Server major: ${server_major}; pg_dump major: ${client_major}"

rm -rf "$OUT_DIR"; mkdir -p "$OUT_DIR"
schema_args=(); for s in "${SCHEMAS[@]}"; do schema_args+=(--schema="$s"); done

# ---- 3. Dumps ----------------------------------------------------------------------------
dump="$OUT_DIR/db-full-${DATE}.dump"
echo "Dumping full database (custom format)..."
pg_dump "$SUPABASE_DB_URL" --format=custom --compress=9 --no-owner --lock-wait-timeout=60s "${schema_args[@]}" --file "$dump"

echo "Dumping live schema (SQL)..."
pg_dump "$SUPABASE_DB_URL" --schema-only --no-owner --lock-wait-timeout=60s "${schema_args[@]}" | gzip -9 > "$OUT_DIR/schema-live-${DATE}.sql.gz"

echo "Dumping public data (SQL)..."
pg_dump "$SUPABASE_DB_URL" --data-only --no-owner --lock-wait-timeout=60s --schema=public | gzip -9 > "$OUT_DIR/data-public-${DATE}.sql.gz"

# ---- 4. Row counts -----------------------------------------------------------------------
echo "Counting rows..."
counts="$OUT_DIR/rowcounts-${DATE}.tsv"
psql "$SUPABASE_DB_URL" -v ON_ERROR_STOP=1 -At -F $'\t' > "$counts" <<'SQL'
select format('select %L as t, count(*) from public.%I', tablename, tablename) from pg_tables where schemaname = 'public' order by tablename \gexec
select 'auth.users', count(*) from auth.users;
SQL

# ---- 5. Verification (fail loudly) ------------------------------------------------------
for f in "$dump" "$OUT_DIR/schema-live-${DATE}.sql.gz" "$OUT_DIR/data-public-${DATE}.sql.gz" "$counts"; do
  size=$(wc -c < "$f")
  [ "$size" -ge "$MIN_BYTES" ] || [ "$f" = "$counts" ] || die "$(basename "$f") is suspiciously small (${size} bytes)"
done
gzip -t "$OUT_DIR/schema-live-${DATE}.sql.gz" "$OUT_DIR/data-public-${DATE}.sql.gz" || die "gzip integrity check failed"
pg_restore --list "$dump" > "$OUT_DIR/.toc.txt" || die "pg_restore cannot read the dump"
public_tables=$(grep -c ' TABLE DATA public ' "$OUT_DIR/.toc.txt" || true)
[ "$public_tables" -ge 1 ] || die "Dump contains no public table data"
grep -q ' TABLE DATA auth users ' "$OUT_DIR/.toc.txt" || die "Dump is missing auth.users data"
counted_tables=$(grep -vc '^auth.users' "$counts" || true)
[ "$counted_tables" -ge 1 ] || die "No public tables found when counting rows"
# Every non-empty public table must have a data entry in the dump.
while IFS=$'\t' read -r tbl cnt; do
  [ "$tbl" = "auth.users" ] && continue
  if [ "$cnt" -gt 0 ] && ! grep -q " TABLE DATA public ${tbl} " "$OUT_DIR/.toc.txt"; then
    die "Table public.${tbl} has ${cnt} rows but is missing from the dump"
  fi
done < "$counts"
rm -f "$OUT_DIR/.toc.txt"

# ---- 6. Manifest + checksums -------------------------------------------------------------
manifest="$OUT_DIR/manifest-${DATE}.json"
{
  printf '{\n'
  printf '  "date_utc": "%s",\n' "$DATE"
  printf '  "created_utc": "%s",\n' "$(date -u +%FT%TZ)"
  printf '  "project_ref": "%s",\n' "$EXPECTED_REF"
  printf '  "server_major": %s,\n' "$server_major"
  printf '  "pg_dump_version": "%s",\n' "$(pg_dump --version | sed -E 's/^pg_dump \(PostgreSQL\) //')"
  printf '  "schemas": ["public", "auth", "storage"],\n'
  printf '  "public_tables": %s,\n' "$public_tables"
  printf '  "files": {\n'
  first=1
  for f in "$OUT_DIR"/*; do
    [ "$(basename "$f")" = "$(basename "$manifest")" ] && continue
    [ $first -eq 1 ] || printf ',\n'
    printf '    "%s": %s' "$(basename "$f")" "$(wc -c < "$f")"
    first=0
  done
  printf '\n  }\n}\n'
} > "$manifest"
( cd "$OUT_DIR" && find . -maxdepth 1 -type f ! -name SHA256SUMS -printf '%f\n' | sort | xargs sha256sum > SHA256SUMS && sha256sum -c --quiet SHA256SUMS )

echo "Backup OK: ${public_tables} public tables; files:"
ls -l "$OUT_DIR"
