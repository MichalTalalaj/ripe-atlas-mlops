#!/usr/bin/env bash
set -euo pipefail

# Apply sql/V<version>__<name>.sql in version order, each exactly once.
# Applied versions are recorded in public.schema_migrations (a minimal Flyway-style runner in bash).
SQL_DIR="${SQL_DIR:-/app/sql}"
export PGOPTIONS='-c client_min_messages=warning'

psql -v ON_ERROR_STOP=1 -q -c "CREATE TABLE IF NOT EXISTS public.schema_migrations (
    version    INT PRIMARY KEY,
    filename   TEXT NOT NULL,
    applied_at TIMESTAMP NOT NULL DEFAULT now()
);"

APPLIED=$(psql -At -c "SELECT version FROM public.schema_migrations")

for f in $(ls "$SQL_DIR"/V*__*.sql | sort -V); do
    name=$(basename "$f")
    version=$(sed -E 's/^V([0-9]+)__.*/\1/' <<< "$name")
    if grep -qx "$version" <<< "$APPLIED"; then
        continue
    fi
    echo "[$(date -u)] Applying migration $name"
    # -1: the migration and its bookkeeping row commit together or not at all
    psql -v ON_ERROR_STOP=1 -q -1 -f "$f" \
         -c "INSERT INTO public.schema_migrations (version, filename) VALUES ($version, '$name');"
done

echo "[$(date -u)] Schema at version $(psql -At -c 'SELECT max(version) FROM public.schema_migrations')"
