#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
unset PGHOST PGHOSTADDR PGPORT PGDATABASE PGUSER PGSERVICE PGSERVICEFILE PGOPTIONS
source_data=${1:?Supply the stopped local quote-to-delivery staging copy}
[[ "$source_data" =~ ^/tmp/fourislands-order-qa\.[A-Za-z0-9]+/data$ ]]
[[ -f "$source_data/PG_VERSION" && ! -e "$source_data/postmaster.pid" ]]
umask 077
work=$(mktemp -d /tmp/fourislands-intake-qa.XXXXXX)
cp -Rp "$source_data" "$work/data"
pg_ctl -D "$work/data" -l "$work/server.log" -o "-c listen_addresses='' -k $work" -w start >/dev/null
trap 'pg_ctl -D "$work/data" -m fast -w stop >/dev/null' EXIT
printf 'Local staging copy: %s\n' "$work"
php linked-intake.php "$work"
