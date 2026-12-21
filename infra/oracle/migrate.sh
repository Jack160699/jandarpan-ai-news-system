#!/usr/bin/env bash
# Copy the Jan Darpan database from the old hosted Supabase project into the self-hosted one.
# Run on the VM. OLD_DB_URL = the old project's direct Postgres connection string
# (Supabase dashboard → Connect → Session pooler). Nothing is printed from either URL.
#   sudo OLD_DB_URL='postgresql://...' bash migrate.sh
set -euo pipefail
: "${OLD_DB_URL:?set OLD_DB_URL}"
STACK_DIR=/opt/jandarpan-db
PGPASS=$(grep '^POSTGRES_PASSWORD=' "$STACK_DIR/.env" | cut -d= -f2)
NEW_DB_URL="postgresql://postgres:${PGPASS}@localhost:5432/postgres"
WORK=/opt/jandarpan-migrate; mkdir -p "$WORK"; cd "$WORK"

echo "1/4 dumping roles-free schema + data (public, storage objects metadata, auth users)…"
pg_dump "$OLD_DB_URL" --no-owner --no-privileges --schema=public -Fc -f public.dump
pg_dump "$OLD_DB_URL" --no-owner --no-privileges --data-only --schema=auth --table=auth.users --table=auth.identities -Fc -f auth.dump || echo "auth export skipped"

echo "2/4 restoring public schema…"
pg_restore --no-owner --no-privileges -d "$NEW_DB_URL" --clean --if-exists public.dump || true
echo "3/4 restoring auth users…"
[ -f auth.dump ] && pg_restore --data-only --disable-triggers -d "$NEW_DB_URL" auth.dump || true

echo "4/4 row counts (old vs new) for the main tables:"
for t in generated_articles news_signals news_events worker_jobs; do
  o=$(psql "$OLD_DB_URL" -Atc "select count(*) from public.$t" 2>/dev/null || echo n/a)
  n=$(psql "$NEW_DB_URL" -Atc "select count(*) from public.$t" 2>/dev/null || echo n/a)
  printf '  %-22s old=%s new=%s\n' "$t" "$o" "$n"
done
echo "Done. Grant API roles if tables were created fresh:"
psql "$NEW_DB_URL" -c "grant usage on schema public to anon, authenticated, service_role; grant all on all tables in schema public to service_role; grant select on all tables in schema public to anon, authenticated;" >/dev/null
