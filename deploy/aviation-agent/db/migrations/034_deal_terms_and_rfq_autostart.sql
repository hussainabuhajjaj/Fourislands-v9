-- Buyers often accept other conditions (NE wanted, NS/OH/SV fine) and mark requests AOG. Both now reach the RFQ text,
-- sellers listing an accepted alternate condition can be approved, and an approved supplier gets its RFQ draft
-- without anyone starting the RFQ agent by hand.
ALTER TABLE aviation.deals ADD COLUMN alternate_conditions text[] NOT NULL DEFAULT '{}'
    CHECK (alternate_conditions <@ ARRAY['NE', 'NS', 'OH', 'SV', 'AR']::text[]);

CREATE FUNCTION aviation.panel_deal_terms(target_deal bigint)
RETURNS TABLE (alternate_conditions text[], aog boolean)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT d.alternate_conditions, d.aog FROM deals d WHERE d.id = target_deal;
$$;

CREATE FUNCTION aviation.set_panel_deal_terms(target_deal bigint, alternates text[], urgent boolean, reviewer text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    target deals%ROWTYPE;
    cleaned text[];
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$' OR alternates IS NULL OR urgent IS NULL
        OR NOT alternates <@ ARRAY['NE', 'NS', 'OH', 'SV', 'AR']::text[] THEN
        RETURN NULL;
    END IF;
    SELECT * INTO target FROM deals WHERE id = target_deal AND status IN ('new', 'needs_review', 'sourcing', 'rfq_sent') FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    -- Fixed order, no duplicates, never the condition the buyer asked for.
    cleaned := ARRAY(SELECT c FROM unnest(ARRAY['NE', 'NS', 'OH', 'SV', 'AR']) WITH ORDINALITY u(c, n)
        WHERE c = ANY (alternates) AND c IS DISTINCT FROM upper(target.condition) ORDER BY n);
    UPDATE deals SET alternate_conditions = cleaned, aog = urgent WHERE id = target_deal;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (target_deal, reviewer, 'deal_terms_changed',
        jsonb_build_object('alternate_conditions', target.alternate_conditions, 'aog', target.aog),
        jsonb_build_object('alternate_conditions', cleaned, 'aog', urgent));
    RETURN target_deal;
END
$$;

-- Same as 032, except a listing in an accepted alternate condition counts as a condition match.
CREATE OR REPLACE FUNCTION aviation.panel_supplier_listings(target_deal bigint)
RETURNS TABLE (id bigint, company text, email text, part_number text, condition text, quantity integer,
    part_matches boolean, condition_matches boolean, quantity_covers boolean, rfq_id bigint,
    found_by text, source_url text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT l.id,c.company,c.email,l.part_number,l.condition,l.quantity,
        l.part_number=p.part_number,
        coalesce(l.condition=upper(d.condition),false) OR l.condition = ANY (d.alternate_conditions),
        coalesce(l.quantity>=d.qty, l.found_by IS NOT NULL), r.id, l.found_by, l.source_url
    FROM deal_supplier_listings l JOIN contacts c ON c.id=l.supplier_id
    JOIN deals d ON d.id=l.deal_id JOIN parts p ON p.id=d.part_id
    LEFT JOIN rfqs r ON r.deal_id=l.deal_id AND r.supplier_id=l.supplier_id
        AND l.part_number=p.part_number AND (l.condition=upper(d.condition) OR l.condition = ANY (d.alternate_conditions))
    WHERE l.deal_id=target_deal ORDER BY l.id;
$$;

-- Same as 014, plus the AOG line and the accepted alternate conditions.
CREATE OR REPLACE FUNCTION aviation.prepare_supplier_rfqs(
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
           concat_ws(E'\n',
               CASE WHEN d.aog THEN 'URGENT - AOG requirement. Please reply with availability as soon as possible.' END,
               'Please quote price and availability for the following:',
               'Part number: ' || d.part_number, 'Quantity: ' || d.qty,
               'Condition: ' || d.condition || CASE WHEN cardinality(d.alternate_conditions) > 0
                   THEN ' (also acceptable: ' || array_to_string(d.alternate_conditions, ', ') || ')' ELSE '' END,
               CASE WHEN cardinality(d.certs_required) > 0
                    THEN 'Required certificates: ' || array_to_string(d.certs_required, ', ') END,
               'Needed by (UTC): ' || to_char(d.deadline AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI'),
               'Please include unit price and currency, available quantity, lead time, certificates and traceability, minimum order, and quote validity.')
    FROM claimed r JOIN request d ON d.id = r.deal_id
    JOIN contacts c ON c.id = r.supplier_id
    ORDER BY r.id;
$$;

-- Approved suppliers whose RFQ has no draft yet, one row per deal, only while agents may draft.
-- prepare_supplier_rfqs claims each RFQ, so two overlapping runs never draft the same RFQ twice.
CREATE FUNCTION aviation.approved_rfqs_awaiting_draft(batch integer)
RETURNS TABLE (deal_id bigint, approved_supplier_ids bigint[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT r.deal_id, array_agg(r.supplier_id ORDER BY r.supplier_id)
    FROM rfqs r JOIN deals d ON d.id = r.deal_id
    WHERE (SELECT mode FROM aviation.agent_control()) IN ('draft', 'send')
      AND d.status = 'sourcing' AND r.status = 'draft' AND r.sent_at IS NULL
      AND r.draft_claimed_at IS NULL AND r.gmail_draft_id IS NULL
    GROUP BY r.deal_id ORDER BY r.deal_id LIMIT least(greatest(batch, 1), 20);
$$;

REVOKE ALL ON FUNCTION aviation.panel_deal_terms(bigint), aviation.set_panel_deal_terms(bigint, text[], boolean, text),
    aviation.approved_rfqs_awaiting_draft(integer) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_deal_terms(bigint), aviation.set_panel_deal_terms(bigint, text[], boolean, text)
            TO aviation_quote;
    END IF;
    -- The RFQ drafts workflow uses the sourcing login locally and the agents' login (031) on the server.
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_sourcing') THEN
        GRANT EXECUTE ON FUNCTION aviation.approved_rfqs_awaiting_draft(integer) TO aviation_sourcing;
    END IF;
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_intake') THEN
        GRANT EXECUTE ON FUNCTION aviation.approved_rfqs_awaiting_draft(integer) TO aviation_intake;
    END IF;
END
$$;
