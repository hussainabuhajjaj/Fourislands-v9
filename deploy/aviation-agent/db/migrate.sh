#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

# Generate psql commands locally so the runner also works through docker compose exec.
{
    cat <<'SQL'
BEGIN;
SELECT pg_advisory_xact_lock(735920, 2);
CREATE SCHEMA IF NOT EXISTS aviation_migrations;
CREATE TABLE IF NOT EXISTS aviation_migrations.applied (
    version text PRIMARY KEY,
    applied_at timestamptz NOT NULL DEFAULT now()
);
SQL
    for file in migrations/*.sql; do
        version=${file##*/}
        [[ "$version" =~ ^[0-9]{3}_[a-z0-9_]+\.sql$ ]]
        printf "SELECT NOT EXISTS (SELECT FROM aviation_migrations.applied WHERE version = '%s') AS pending \\gset\n" "$version"
        printf '%s\n' '\if :pending'
        cat -- "$file"
        printf "\nINSERT INTO aviation_migrations.applied (version) VALUES ('%s');\n" "$version"
        printf '%s\n' '\endif'
    done
    printf 'COMMIT;\n'
} | psql -X -v ON_ERROR_STOP=1 "$@"
