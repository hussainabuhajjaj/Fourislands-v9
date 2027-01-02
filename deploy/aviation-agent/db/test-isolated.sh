#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

# A private socket directory and disabled TCP listener keep this cluster local.
# PostgreSQL on macOS stops with "postmaster became multithreaded" without a C locale.
export LC_ALL=C
unset PGHOST PGHOSTADDR PGPORT PGDATABASE PGUSER PGSERVICE PGSERVICEFILE PGOPTIONS
umask 077
work=$(mktemp -d /tmp/fourislands-db.XXXXXX)
cleanup() {
    if [[ -f "$work/data/postmaster.pid" ]]; then
        pg_ctl -D "$work/data" -m fast -w stop >/dev/null || return
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
initdb -D "$work/data" -U aviation_test_owner --auth=trust --no-locale >/dev/null
pg_ctl -D "$work/data" -l "$work/server.log" -o "-c listen_addresses='' -k $work" -w start >/dev/null

connection=(-h "$work" -U aviation_test_owner)
psql -X -v ON_ERROR_STOP=1 "${connection[@]}" -d postgres -c 'CREATE DATABASE aviation_test' >/dev/null
connection+=(-d aviation_test)
bash migrate.sh "${connection[@]}" > "$work/migrations.log" 2>&1 || {
    cat "$work/migrations.log" >&2
    exit 1
}
psql -X -v ON_ERROR_STOP=1 "${connection[@]}" -f seed.sql >/dev/null
for fixture in test.sql test_intake.sql test_sourcing.sql test_quote_margin_inputs.sql test_fulfillment.sql test_agent_controls.sql test_agent_board.sql test_agent_sending.sql test_negotiation.sql test_mailbox.sql test_buyer_reply.sql test_supplier_finder.sql test_deal_terms.sql test_supplier_replies.sql test_offer_to_quote.sql test_buyer_condition.sql test_offer_price_changed.sql test_agents_run_deals.sql test_agent_orders.sql test_manager_findings.sql test_quote_block_reason.sql test_reply_reporting.sql test_hidden_reply.sql test_offer_without_email.sql test_repeated_follow_up.sql test_offer_reminder.sql test_supplier_leads.sql test_offer_rejection.sql test_agent_reports.sql test_agent_notifications.sql test_stockmarket_digest.sql test_role_grants.sql; do
    printf 'Running %s\n' "$fixture"
    psql -X -v ON_ERROR_STOP=1 "${connection[@]}" -f "$fixture"
done
