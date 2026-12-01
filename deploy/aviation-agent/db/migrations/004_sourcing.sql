CREATE FUNCTION aviation.rank_suppliers(
    target_deal bigint, result_limit integer DEFAULT 5, compare_currency text DEFAULT 'USD'
) RETURNS TABLE (
    supplier_id bigint, supplier_email text, condition_match boolean,
    certificates_match boolean, historical_quote_rate numeric, comparable_price numeric
)
LANGUAGE sql STABLE
SET search_path = pg_catalog, aviation
AS $$
    SELECT c.id, c.email,
           coalesce(bool_or(d.condition IS NULL OR upper(q.condition) = upper(d.condition))
               FILTER (WHERE q.id IS NOT NULL), false),
           coalesce(bool_or(d.certs_required <@ q.certs_offered), false),
           count(DISTINCT r.id) FILTER (WHERE q.id IS NOT NULL)::numeric
               / nullif(count(DISTINCT r.id), 0),
           min(q.price) FILTER (WHERE q.currency = compare_currency
               AND (d.condition IS NULL OR upper(q.condition) = upper(d.condition))
               AND d.certs_required <@ q.certs_offered)
    FROM deals d
    JOIN deals history ON history.part_id = d.part_id AND history.id <> d.id
    JOIN rfqs r ON r.deal_id = history.id AND r.sent_at IS NOT NULL
    JOIN contacts c ON c.id = r.supplier_id AND c.type = 'supplier'
    LEFT JOIN supplier_quotes q ON q.rfq_id = r.id AND q.confidence >= 0.75
    WHERE d.id = target_deal AND c.id <> d.buyer_id
      AND c.email <> (SELECT email FROM contacts WHERE id = d.buyer_id)
    GROUP BY c.id, c.email
    ORDER BY 3 DESC, 4 DESC, 5 DESC, 6 ASC NULLS LAST, c.id
    LIMIT greatest(0, least(coalesce(result_limit, 5), 50));
$$;

ALTER TABLE aviation.rfqs
    ADD COLUMN draft_claimed_at timestamptz,
    ADD COLUMN gmail_draft_id text UNIQUE;

CREATE FUNCTION aviation.prepare_supplier_rfqs(
    target_deal bigint, result_limit integer DEFAULT 5, compare_currency text DEFAULT 'USD'
) RETURNS TABLE (rfq_id bigint, supplier_email text, subject text, message text)
LANGUAGE sql
SET search_path = pg_catalog, aviation
AS $$
    WITH request AS (
        SELECT d.*, coalesce(p.aliases[1], p.part_number) AS part_number
        FROM deals d JOIN parts p ON p.id = d.part_id
        WHERE d.id = target_deal AND d.status = 'sourcing'
    ), claimed AS (
        INSERT INTO rfqs AS existing (deal_id, supplier_id, draft_claimed_at)
        SELECT d.id, s.supplier_id, now()
        FROM request d, aviation.rank_suppliers(target_deal, result_limit, compare_currency) s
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
               'Needed by (UTC): ' || to_char(d.deadline AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI'))
    FROM claimed r JOIN request d ON d.id = r.deal_id
    JOIN contacts c ON c.id = r.supplier_id
    ORDER BY r.id;
$$;

CREATE FUNCTION aviation.record_supplier_draft(target_rfq bigint, draft_id text)
RETURNS bigint
LANGUAGE sql
SET search_path = pg_catalog, aviation
AS $$
    UPDATE rfqs SET gmail_draft_id = draft_id
    WHERE id = target_rfq AND draft_claimed_at IS NOT NULL
      AND draft_id IS NOT NULL AND btrim(draft_id) <> ''
      AND (gmail_draft_id IS NULL OR gmail_draft_id = draft_id)
    RETURNING id;
$$;

REVOKE EXECUTE ON FUNCTION aviation.rank_suppliers(bigint, integer, text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION aviation.prepare_supplier_rfqs(bigint, integer, text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION aviation.record_supplier_draft(bigint, text) FROM PUBLIC;
