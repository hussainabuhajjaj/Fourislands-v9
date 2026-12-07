#!/usr/bin/env bash
set -euo pipefail
umask 077
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

backup_root=${1:-/var/backups/fourislands-aviation}
install -d -m 0700 -- "$backup_root"
backup_root=$(realpath -- "$backup_root")
exec 9>"$backup_root/.backup.lock"
flock -n 9

compose=(bash ./docker-command.sh compose)
if [[ -z "$("${compose[@]}" ps --status running -q n8n)" ]]; then
    printf '%s\n' 'n8n must be running before a scheduled backup.' >&2
    exit 1
fi

backup_stamp=$(date -u +%Y%m%dT%H%M%SZ)
staging=$(mktemp -d "$backup_root/.backup-${backup_stamp}.XXXXXX")
restart_n8n=false

finish_backup() {
    local result=$?
    if "$restart_n8n"; then
        "${compose[@]}" start --wait --wait-timeout 180 n8n || result=1
    fi
    if (( result != 0 )); then
        printf '%s\n' "Backup failed. Inspect temporary files in $staging." >&2
    fi
    exit "$result"
}
trap finish_backup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

restart_n8n=true
"${compose[@]}" stop n8n
"${compose[@]}" exec -T postgres sh -ec \
    'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc --no-owner --no-privileges' \
    > "$staging/postgres.dump"
"${compose[@]}" run --rm -T --no-deps --entrypoint node n8n - <<'JS' > "$staging/n8n-settings.json"
const { createHash } = require('node:crypto');
const { readFileSync } = require('node:fs');
const { encryptionKey, ...settings } = JSON.parse(readFileSync('/home/node/.n8n/config', 'utf8'));
if (!encryptionKey || encryptionKey !== process.env.N8N_ENCRYPTION_KEY) {
    throw new Error('The n8n settings key does not match N8N_ENCRYPTION_KEY.');
}
const keyFingerprint = createHash('sha256').update(encryptionKey).digest('hex');
console.log(JSON.stringify({ keyFingerprint, settings }));
JS
"${compose[@]}" run --rm -T --no-deps --user 0 --entrypoint tar n8n \
    -C /home/node/.n8n --exclude=./config -czf - . > "$staging/n8n-data.tar.gz"
"${compose[@]}" config --images | LC_ALL=C sort > "$staging/images.txt"

"${compose[@]}" start --wait --wait-timeout 180 n8n
restart_n8n=false
(
    cd -- "$staging"
    sha256sum postgres.dump n8n-data.tar.gz n8n-settings.json images.txt > SHA256SUMS
)
final_backup="$backup_root/backup-$backup_stamp"
mv -T --no-clobber -- "$staging" "$final_backup"
test ! -d "$staging"

# Prune successful, published backup sets once they are 14 days old.
find "$backup_root" -maxdepth 1 -type d \
    -name 'backup-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z' \
    -mmin +20159 -exec sh -c '
        for directory do
            [ -f "$directory/SHA256SUMS" ] || continue
            rm -f -- "$directory/postgres.dump" "$directory/n8n-data.tar.gz" \
                "$directory/n8n-settings.json" "$directory/images.txt" "$directory/SHA256SUMS" || exit
            rmdir -- "$directory" || exit
        done
    ' sh {} +
printf 'Backup complete: %s\n' "$final_backup"
