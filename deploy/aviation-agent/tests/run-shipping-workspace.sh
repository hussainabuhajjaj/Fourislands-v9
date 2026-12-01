#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.."
unset PGHOST PGHOSTADDR PGPORT PGDATABASE PGUSER PGSERVICE PGSERVICEFILE PGOPTIONS
source_data=${1:?Supply the stopped local completed staging data directory}
[[ "$source_data" =~ ^/tmp/fourislands-delivery-qa\.[A-Za-z0-9]+/data$ ]]
[[ -f "$source_data/PG_VERSION" && ! -e "$source_data/postmaster.pid" ]]
umask 077
work=$(mktemp -d /tmp/fourislands-shipping-qa.XXXXXX)
cp -Rp "$source_data" "$work/data"
pg_ctl -D "$work/data" -l "$work/server.log" -o "-c listen_addresses='' -k $work" -w start >/dev/null
trap 'pg_ctl -D "$work/data" -m fast -w stop >/dev/null' EXIT
connection=(-X -h "$work" -U postgres -d postgres -v ON_ERROR_STOP=1)
psql "${connection[@]}" -q -1 -f deploy/aviation-agent/db/migrations/023_shipping_readiness.sql
snapshot() {
    psql "${connection[@]}" -Atc "
        SELECT jsonb_build_array(
            (SELECT jsonb_agg(to_jsonb(d) ORDER BY id) FROM aviation.deals d WHERE id IN (1,2)),
            (SELECT jsonb_agg(to_jsonb(q) ORDER BY id) FROM aviation.customer_quotes q WHERE deal_id IN (1,2)),
            (SELECT jsonb_agg(to_jsonb(b) ORDER BY id) FROM aviation.buyer_purchase_orders b WHERE deal_id IN (1,2)),
            (SELECT jsonb_agg(to_jsonb(p) ORDER BY p.id) FROM aviation.supplier_purchases p
                JOIN aviation.buyer_purchase_orders b ON b.id=p.buyer_purchase_order_id WHERE b.deal_id IN (1,2)),
            (SELECT jsonb_agg(to_jsonb(x) ORDER BY id) FROM aviation.documents x WHERE deal_id IN (1,2)),
            (SELECT jsonb_agg(to_jsonb(f) ORDER BY deal_id) FROM aviation.deal_fulfillment f WHERE deal_id IN (1,2)),
            (SELECT jsonb_agg(to_jsonb(s) ORDER BY id) FROM aviation.shipments s WHERE deal_id IN (1,2)),
            (SELECT jsonb_agg(to_jsonb(a) ORDER BY id) FROM aviation.audit_log a WHERE deal_id IN (1,2))
        );"
}
before=$(snapshot)
printf 'Local staging copy: %s\n' "$work"
FOURISLANDS_SHIPPING_QA_SOCKET="$work" APP_CONFIG_CACHE="$work/unused-config.php" APP_ROUTES_CACHE="$work/unused-routes.php" \
    vendor/bin/phpunit deploy/aviation-agent/tests/ShippingWorkspaceTest.php
[[ "$(snapshot)" == "$before" ]]
psql "${connection[@]}" -c "SELECT d.id,d.status,s.id AS shipment_id,s.tracking_number,count(x.id) AS document_versions
    FROM aviation.deals d JOIN aviation.shipments s ON s.deal_id=d.id JOIN aviation.documents x ON x.deal_id=d.id
    WHERE d.source='test' AND d.source_request_id='shipping-workspace' GROUP BY d.id,s.id"
printf 'Deal 1 and Deal 2 snapshots unchanged.\n'
