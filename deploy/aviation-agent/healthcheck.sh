#!/usr/bin/env bash
set -euo pipefail
umask 077
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

mode=${1:---check}
case "$mode" in
    --check|--notify|--test-email) ;;
    *) printf 'Usage: %s [--check|--notify|--test-email]\n' "$0" >&2; exit 2 ;;
esac

send_alert() {
    local subject=$1 message=$2
    if [[ ! ${ALERT_EMAIL:-} =~ ^[[:alnum:]._%+-]+@[[:alnum:].-]+\.[[:alpha:]]{2,}$ ]]; then
        printf '%s\n' 'Set ALERT_EMAIL to a single valid recipient.' >&2
        return 1
    fi
    if [[ -n ${ALERT_SMTP_HOST:-} ]]; then
        python3 ./send_alert.py "$subject" "$message"
        return
    fi
    printf 'To: %s\nSubject: %s\nContent-Type: text/plain; charset=UTF-8\n\n%s\n' \
        "$ALERT_EMAIL" "$subject" "$message" | /usr/sbin/sendmail -oi -t
}

if [[ "$mode" == --test-email ]]; then
    send_alert '[Fourislands] n8n monitoring delivery test' \
        'This is the requested one-time check of the aviation agent monitoring mail channel.'
    exit
fi

if [[ "$mode" == --notify ]]; then
    backup_root=/var/backups/fourislands-aviation
    state_root=/var/lib/fourislands-aviation
    install -d -m 0700 -- "$backup_root" "$state_root"
    exec 9>>"$backup_root/.backup.lock"
    if ! flock -sn 9; then
        printf '%s\n' 'Monitoring deferred during the scheduled backup.'
        exit 0
    fi
    exec 8>"$state_root/.monitor.lock"
    flock -n 8 || exit 0
fi

failed=()
if ! timeout 15 bash ./docker-command.sh compose exec -T postgres sh -ec \
    'PGPASSWORD="$POSTGRES_PASSWORD" psql -XAtq -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "SELECT 1"' \
    | grep -qx 1; then
    failed+=(PostgreSQL)
fi
if ! curl -fsS --max-time 10 -o /dev/null http://127.0.0.1:5678/healthz/readiness; then
    failed+=(n8n)
fi

current=healthy
if (( ${#failed[@]} )); then
    current="unhealthy: ${failed[*]}"
fi
printf '%s\n' "$current"

if [[ "$mode" == --notify ]]; then
    state="$state_root/health"
    previous=healthy
    if [[ -f "$state" ]]; then
        read -r previous < "$state" || previous=unknown
    fi
    if [[ "$previous" != "$current" ]]; then
        send_alert "[Fourislands] Aviation agents $current" \
            "The aviation agent stack on $(hostname -f) is $current. Previous result: $previous. Check journalctl -u fourislands-aviation-health and docker compose ps."
        printf '%s\n' "$current" > "$state.next"
        mv -fT -- "$state.next" "$state"
    fi
fi
[[ "$current" == healthy ]]
