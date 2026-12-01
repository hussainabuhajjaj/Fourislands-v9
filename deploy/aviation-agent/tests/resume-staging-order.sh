#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
unset PGHOST PGHOSTADDR PGPORT PGDATABASE PGUSER PGSERVICE PGSERVICEFILE PGOPTIONS
source_data=${1:?Supply the stopped local staging cluster data directory}
[[ "$source_data" =~ ^/tmp/fourislands-staging-n8n\.[A-Za-z0-9]+/db$ ]]
[[ -f "$source_data/PG_VERSION" && ! -e "$source_data/postmaster.pid" ]]
umask 077
work=$(mktemp -d /tmp/fourislands-order-qa.XXXXXX)
cp -Rp "$source_data" "$work/data"
pg_ctl -D "$work/data" -l "$work/server.log" -o "-c listen_addresses='' -k $work" -w start >/dev/null
trap 'pg_ctl -D "$work/data" -m fast -w stop >/dev/null' EXIT
printf 'Local staging copy: %s\n' "$work"
php resume-staging-order.php "$work"
psql -X -h "$work" -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
SELECT d.id, d.status, q.version, q.gmail_draft_id, b.id AS buyer_po_id,
       b.invoice_ninja_invoice_id, s.id AS supplier_purchase_id,
       s.invoice_ninja_purchase_order_id, f.delivery_reference
FROM aviation.deals d
JOIN aviation.customer_quotes q ON q.deal_id=d.id
JOIN aviation.buyer_purchase_orders b ON b.deal_id=d.id AND b.customer_quote_id=q.id
JOIN aviation.supplier_purchases s ON s.buyer_purchase_order_id=b.id
JOIN aviation.deal_fulfillment f ON f.deal_id=d.id
WHERE d.source='test' AND d.source_request_id='quote-margin-inputs';
SQL
