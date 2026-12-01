#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
work=$(mktemp -d /tmp/fourislands-n8n-qa.XXXXXX)
container=''
server=''
cleanup() {
    if [[ -n "$container" ]]; then docker rm -f "$container" >/dev/null 2>&1 || true; fi
    if [[ -n "$server" ]]; then kill "$server" 2>/dev/null || true; fi
    rm -rf -- "$work"
}
trap cleanup EXIT
chmod 755 "$work"
mkdir "$work/state"
# The n8n image runs as UID 1000 and this directory holds only disposable fixture state.
chmod 777 "$work/state"
node quote-workflows.js "$work" serve &
server=$!
for ((attempt = 0; attempt < 30; attempt++)); do
    [[ -s "$work/port" ]] && break
    sleep 0.1
done
port=$(cat "$work/port")
node quote-workflows.js "$work" generate "http://host.docker.internal:$port"
container=$(docker run -d --rm --entrypoint sh -v "$work:/qa:ro" -v "$work/state:/qa/state" \
    -e N8N_USER_FOLDER=/qa/state -e N8N_DIAGNOSTICS_ENABLED=false \
    -e N8N_VERSION_NOTIFICATIONS_ENABLED=false -e N8N_RUNNERS_ENABLED=false \
    -e N8N_ENCRYPTION_KEY=disposable-fourislands-fixture-only \
    docker.n8n.io/n8nio/n8n:2.48.7 -c 'sleep 3600')
for input in credentials workflow; do
    file=workflows
    if [[ "$input" == credentials ]]; then file=credentials; fi
    if ! docker exec "$container" n8n "import:$input" --input="/qa/$file.json" >"$work/import.log" 2>&1; then
        tail -40 "$work/import.log"
        exit 1
    fi
done
for workflow in sourcing intake verified followup margin reply rfq invoice purchase export dashboard export dashboard; do
    if ! docker exec "$container" n8n execute --id="fixtureFourislands$workflow" >"$work/execute.log" 2>&1; then
        cat "$work/execute.log"
        exit 1
    fi
    printf 'Executed %s\n' "$workflow"
done
curl --silent --show-error --fail-with-body "http://127.0.0.1:$port/verify"
printf '\n'
