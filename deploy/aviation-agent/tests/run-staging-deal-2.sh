#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.."
unset PGHOST PGHOSTADDR PGPORT PGDATABASE PGUSER PGSERVICE PGSERVICEFILE PGOPTIONS
source_data=${1:?Supply the stopped linked intake staging data directory}
[[ "$source_data" =~ ^/tmp/fourislands-intake-qa\.[A-Za-z0-9]+/data$ ]]
[[ -f "$source_data/PG_VERSION" && ! -e "$source_data/postmaster.pid" ]]
umask 077
work=$(mktemp -d /tmp/fourislands-delivery-qa.XXXXXX)
cp -Rp "$source_data" "$work/data"
start() { pg_ctl -D "$work/data" -l "$work/server.log" -o "-c listen_addresses='' -k $work" -w start >/dev/null; }
stop() { pg_ctl -D "$work/data" -m fast -w stop >/dev/null; }
start
trap 'if [[ -f "$work/data/postmaster.pid" ]]; then stop; fi' EXIT
printf 'Local staging copy: %s\n' "$work"
FOURISLANDS_DELIVERY_QA_SOCKET="$work" APP_CONFIG_CACHE="$work/unused-config.php" APP_ROUTES_CACHE="$work/unused-routes.php" \
    vendor/bin/phpunit deploy/aviation-agent/tests/CompleteStagingDealTest.php
stop
start
PGOPTIONS='-c default_transaction_read_only=on' psql -X -h "$work" -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
SELECT d.id, d.status, q.id AS quote_id, q.version, q.gmail_draft_id, b.id AS buyer_po_id,
       b.invoice_ninja_invoice_id AS invoice_id, s.id AS supplier_purchase_id,
       s.invoice_ninja_purchase_order_id AS supplier_po_id, sh.id AS shipment_id,
       f.delivery_reference, (SELECT array_agg(id ORDER BY id) FROM aviation.documents WHERE deal_id=d.id) AS documents
FROM aviation.deals d
JOIN aviation.customer_quotes q ON q.deal_id=d.id
JOIN aviation.buyer_purchase_orders b ON b.customer_quote_id=q.id AND b.deal_id=d.id
JOIN aviation.supplier_purchases s ON s.buyer_purchase_order_id=b.id
JOIN aviation.shipments sh ON sh.deal_id=d.id
JOIN aviation.deal_fulfillment f ON f.deal_id=d.id
WHERE d.id=2 AND q.id=2;
DO $$
BEGIN
    ASSERT (SELECT status FROM aviation.deals WHERE id=2) = 'delivered';
    ASSERT (SELECT count(*) FROM aviation.buyer_purchase_orders WHERE deal_id=2) = 1;
    ASSERT (SELECT count(*) FROM aviation.shipments WHERE deal_id=2 AND status='delivered') = 1;
    ASSERT (SELECT count(*) FROM aviation.documents WHERE deal_id=2) = 5;
    ASSERT (SELECT count(*) FROM aviation.audit_log WHERE deal_id=2 AND action='qa_tracking_event') = 2;
    ASSERT (SELECT status FROM aviation.deals WHERE id=1) = 'delivered';
END
$$;
SQL
