#!/usr/bin/env bash
set -euo pipefail
umask 077

if [[ $# != 1 || ! -d "$1" ]]; then
    printf 'Usage: %s BACKUP_DIRECTORY\n' "$0" >&2
    exit 2
fi
backup=$(cd -- "$1" && pwd -P)
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
(
    cd -- "$backup"
    sha256sum postgres.dump n8n-data.tar.gz n8n-settings.json images.txt | cmp - SHA256SUMS
)

project="fourislands-restore-$(date -u +%Y%m%d%H%M%S)-$(openssl rand -hex 4)"
compose=(bash ./docker-command.sh compose -p "$project" -f docker-compose.yml -f docker-compose.restore.yml)
"${compose[@]}" config --images | LC_ALL=C sort | cmp - "$backup/images.txt"

finish_restore() {
    local result=$?
    "${compose[@]}" down || result=1
    printf 'Restore volumes retained for inspection under project %s.\n' "$project"
    exit "$result"
}
trap finish_restore EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

"${compose[@]}" up -d --wait --wait-timeout 120 postgres
"${compose[@]}" exec -T postgres sh -ec \
    'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --single-transaction --no-owner --no-privileges' \
    < "$backup/postgres.dump"
"${compose[@]}" run --rm -T --no-deps --user 0 --entrypoint tar n8n \
    -C /home/node/.n8n -xzpf - < "$backup/n8n-data.tar.gz"
"${compose[@]}" run --rm -T --no-deps --entrypoint node n8n -e '
    const { createHash } = require("node:crypto");
    const { readFileSync, writeFileSync } = require("node:fs");
    const { keyFingerprint, settings } = JSON.parse(readFileSync(0, "utf8"));
    const encryptionKey = process.env.N8N_ENCRYPTION_KEY;
    if (createHash("sha256").update(encryptionKey).digest("hex") !== keyFingerprint) {
        throw new Error("Use the original N8N_ENCRYPTION_KEY for this backup.");
    }
    writeFileSync("/home/node/.n8n/config", JSON.stringify({ ...settings, encryptionKey }), { mode: 0o600, flag: "wx" });
' < "$backup/n8n-settings.json"

# Disable live triggers in the isolated copy before starting the editor.
"${compose[@]}" exec -T postgres sh -ec \
    'psql -X -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"' <<'SQL'
UPDATE workflow_entity SET active = false, "activeVersionId" = NULL WHERE active OR "activeVersionId" IS NOT NULL;
UPDATE execution_entity SET status = 'canceled', finished = true, "waitTill" = NULL WHERE status IN ('new', 'running', 'waiting');
SELECT count(*) AS restored_workflow_count FROM workflow_entity;
SQL

"${compose[@]}" up -d --wait --wait-timeout 240
"${compose[@]}" exec -T n8n sh -es <<'SH'
work=$(mktemp -d)
id=$(node -p 'require("node:crypto").randomBytes(8).toString("hex")')
printf '[{"id":"%s","name":"Backup restore canary","type":"httpBasicAuth","data":{"user":"restore-canary","password":"inert-fixture"}}]\n' "$id" > "$work/in.json"
n8n import:credentials --input="$work/in.json"
n8n export:credentials --id="$id" --decrypted --output="$work/out.json"
node -e 'const [credential] = require(process.argv[1]); if (credential?.data?.password !== "inert-fixture") process.exit(1);' "$work/out.json"
SH
printf 'Restore passed: database, n8n data, readiness and credential encryption.\n'
