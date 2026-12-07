CREATE FUNCTION aviation.prepare_supplier_rfqs(
    target_deal bigint, result_limit integer, compare_currency text, approved_supplier_ids bigint[]
) RETURNS TABLE (rfq_id bigint, supplier_email text, subject text, message text)
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH request AS (
        SELECT d.*, coalesce(p.aliases[1], p.part_number) AS part_number
        FROM deals d JOIN parts p ON p.id = d.part_id
        WHERE d.id = target_deal AND d.status = 'sourcing'
    ), selected AS (
        SELECT s.supplier_id
        FROM aviation.rank_suppliers(target_deal, result_limit, compare_currency) s
        WHERE approved_supplier_ids IS NULL
        UNION ALL
        SELECT c.id
        FROM contacts c CROSS JOIN request d
        WHERE c.id = ANY(approved_supplier_ids) AND c.type = 'supplier'
          AND c.email <> (SELECT email FROM contacts WHERE id = d.buyer_id)
          AND cardinality(approved_supplier_ids) <= 50
    ), claimed AS (
        INSERT INTO rfqs AS existing (deal_id, supplier_id, draft_claimed_at)
        SELECT d.id, s.supplier_id, now()
        FROM request d CROSS JOIN selected s
        ORDER BY s.supplier_id
        ON CONFLICT (deal_id, supplier_id) DO UPDATE SET draft_claimed_at = excluded.draft_claimed_at
        WHERE existing.status = 'draft' AND existing.sent_at IS NULL
          AND existing.draft_claimed_at IS NULL AND existing.gmail_draft_id IS NULL
        RETURNING id, deal_id, supplier_id
    )
    SELECT r.id, c.email, 'RFQ ' || r.id || ' - ' || d.part_number,
           concat_ws(E'\n', 'Please quote price and availability for the following:',
               'Part number: ' || d.part_number, 'Quantity: ' || d.qty,
               'Condition: ' || d.condition,
               CASE WHEN cardinality(d.certs_required) > 0
                    THEN 'Required certificates: ' || array_to_string(d.certs_required, ', ') END,
               'Needed by (UTC): ' || to_char(d.deadline AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI'),
               'Please include unit price and currency, available quantity, lead time, certificates and traceability, minimum order, and quote validity.')
    FROM claimed r JOIN request d ON d.id = r.deal_id
    JOIN contacts c ON c.id = r.supplier_id
    ORDER BY r.id;
$$;


REVOKE EXECUTE ON FUNCTION aviation.prepare_supplier_rfqs(bigint, integer, text, bigint[]) FROM PUBLIC;

CREATE OR REPLACE FUNCTION aviation.prepare_supplier_rfqs(
    target_deal bigint, result_limit integer DEFAULT 5, compare_currency text DEFAULT 'USD'
) RETURNS TABLE (rfq_id bigint, supplier_email text, subject text, message text)
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT * FROM aviation.prepare_supplier_rfqs(target_deal, result_limit, compare_currency, NULL::bigint[]);
$$;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'aviation_sourcing') THEN
        GRANT EXECUTE ON FUNCTION aviation.prepare_supplier_rfqs(bigint, integer, text, bigint[]) TO aviation_sourcing;
    END IF;
END
$$;
