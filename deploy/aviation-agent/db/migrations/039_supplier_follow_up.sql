-- After the reader records a supplier offer, the agent drafts the reply in the supplier's thread: it asks for every
-- missing or unaccepted term and negotiates the price. Text and figures come from the deal and the stored offers only,
-- never from the AI. A price figure appears only when a lower offer on the same deal is comparable (same currency,
-- per-unit basis confirmed on both); otherwise the agent asks for the best price. Every draft waits for approval.
ALTER TABLE aviation.supplier_reply_reviews
    ADD COLUMN follow_up_claimed_at timestamptz,
    ADD COLUMN follow_up_draft_id text UNIQUE CHECK (follow_up_draft_id ~ '^[A-Za-z0-9_-]{1,128}$');

CREATE FUNCTION aviation.supplier_follow_up_body(target_gmail text)
RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH offer AS (
        SELECT q.*, r.id AS rfq_number, d.id AS deal, d.qty, d.condition AS wanted, d.alternate_conditions,
               d.certs_required, coalesce(p.aliases[1], p.part_number) AS part_number,
               NOT (q.review_reasons && ARRAY['price_basis', 'currency']) AS comparable
        FROM supplier_reply_reviews v JOIN supplier_quotes q ON q.id = v.quote_id
        JOIN rfqs r ON r.id = q.rfq_id JOIN deals d ON d.id = r.deal_id JOIN parts p ON p.id = d.part_id
        WHERE v.gmail_id = target_gmail
    ), rival AS (
        SELECT min(x.price) AS price FROM offer o
        JOIN rfqs xr ON xr.deal_id = o.deal JOIN supplier_quotes x ON x.rfq_id = xr.id
        WHERE o.comparable AND x.id <> o.id AND x.currency = o.currency AND x.price > 0 AND x.price < o.price
          AND NOT (x.review_reasons && ARRAY['price_basis', 'currency'])
          AND (x.valid_until IS NULL OR x.valid_until > now())
    ), wanted AS (
        SELECT o.wanted || CASE WHEN cardinality(o.alternate_conditions) > 0
                   THEN ' (also acceptable: ' || array_to_string(o.alternate_conditions, ', ') || ')' ELSE '' END AS condition,
               coalesce(nullif(array_to_string(o.certs_required, ', '), ''), 'certificates and traceability') AS certs
        FROM offer o
    ), asks AS (
        SELECT row_number() OVER (ORDER BY a.position) || '. ' || a.line AS line
        FROM offer o CROSS JOIN wanted w CROSS JOIN LATERAL (VALUES
            (1, CASE WHEN 'price_basis' = ANY (o.review_reasons)
                THEN 'Is ' || coalesce(o.currency || ' ', '') || o.price || ' the price per unit or for the full quantity of ' || o.qty || '?' END),
            (2, CASE WHEN 'currency' = ANY (o.review_reasons) THEN 'The currency of your price.' END),
            (3, CASE WHEN 'condition' = ANY (o.review_reasons) THEN 'The condition of the parts (we require ' || w.condition || ').' END),
            (4, CASE WHEN 'condition_not_accepted' = ANY (o.review_reasons)
                THEN 'We require ' || w.condition || '. Can you offer that condition?' END),
            (5, CASE WHEN o.review_reasons && ARRAY['certificates', 'certificates_missing']
                THEN 'That each unit comes with ' || w.certs || '.' END),
            (6, CASE WHEN 'quantity' = ANY (o.review_reasons) THEN 'Whether you can supply the full quantity of ' || o.qty || '.' END),
            (7, CASE WHEN o.valid_until IS NULL THEN 'How long your quote is valid.' END)
        ) a (position, line)
        WHERE a.line IS NOT NULL
    )
    SELECT concat_ws(E'\n',
        'Hello,', '',
        'Thank you for your quote for part number ' || o.part_number || ' (RFQ ' || o.rfq_number || ').',
        CASE WHEN EXISTS (SELECT FROM asks) THEN E'\nTo complete our review, please confirm:\n'
            || (SELECT string_agg(line, E'\n' ORDER BY line) FROM asks) END,
        '',
        CASE WHEN rival.price IS NOT NULL
             THEN 'We have received a lower offer of ' || o.currency || ' ' || rival.price
                  || ' per unit for the same part. Can you match or improve on it?'
             ELSE 'Please let us know your best price for the quantity of ' || o.qty || '.' END,
        E'\n' || (SELECT signature FROM agent_controls WHERE id = 1))
    FROM offer o CROSS JOIN rival;
$$;

-- Recorded offers on open deals with a still-open RFQ, drafted once; a claim older than 15 minutes is retried.
CREATE FUNCTION aviation.claim_supplier_follow_ups(batch integer)
RETURNS TABLE (gmail_id text, deal_id bigint, body text)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH claimed AS (
        UPDATE supplier_reply_reviews v SET follow_up_claimed_at = now()
        WHERE v.gmail_id IN (
            SELECT x.gmail_id FROM supplier_reply_reviews x
            JOIN supplier_quotes q ON q.id = x.quote_id JOIN rfqs r ON r.id = q.rfq_id JOIN deals d ON d.id = r.deal_id
            WHERE x.outcome IN ('quote', 'quote_needs_review') AND x.follow_up_draft_id IS NULL
              AND (x.follow_up_claimed_at IS NULL OR x.follow_up_claimed_at < now() - interval '15 minutes')
              AND (SELECT c.mode FROM aviation.agent_control() c) IN ('draft', 'send')
              AND d.status IN ('rfq_sent', 'quotes_received') AND r.status IN ('sent', 'quoted')
            ORDER BY x.gmail_id LIMIT least(greatest(batch, 1), 10) FOR UPDATE OF x SKIP LOCKED)
        RETURNING v.gmail_id, v.deal_id
    )
    SELECT c.gmail_id, c.deal_id, aviation.supplier_follow_up_body(c.gmail_id) FROM claimed c;
$$;

-- The Gmail draft joins the approval queue as supplier_follow_up; it is never auto-approved.
CREATE FUNCTION aviation.record_supplier_follow_up_draft(target_gmail text, draft_id text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    review supplier_reply_reviews%ROWTYPE;
    queued bigint;
BEGIN
    IF draft_id IS NULL OR draft_id !~ '^[A-Za-z0-9_-]{1,128}$' THEN RETURN NULL; END IF;
    UPDATE supplier_reply_reviews SET follow_up_draft_id = draft_id
    WHERE gmail_id = target_gmail AND follow_up_claimed_at IS NOT NULL AND follow_up_draft_id IS NULL
    RETURNING * INTO review;
    IF NOT FOUND THEN RETURN NULL; END IF;
    INSERT INTO approvals (deal_id, message_type, gmail_draft_id)
    VALUES (review.deal_id, 'supplier_follow_up', draft_id) RETURNING id INTO queued;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (review.deal_id, 'agent:supplier-replies', 'supplier_follow_up_drafted',
        jsonb_build_object('gmail_id', target_gmail, 'quote_id', review.quote_id),
        jsonb_build_object('approval_id', queued, 'gmail_draft_id', draft_id));
    RETURN queued;
END
$$;

REVOKE ALL ON FUNCTION aviation.supplier_follow_up_body(text), aviation.claim_supplier_follow_ups(integer),
    aviation.record_supplier_follow_up_draft(text, text) FROM PUBLIC;
DO $$
DECLARE role_name text;
BEGIN
    FOREACH role_name IN ARRAY ARRAY['aviation_sourcing', 'aviation_intake'] LOOP
        IF EXISTS (SELECT FROM pg_roles WHERE rolname = role_name) THEN
            EXECUTE format('GRANT EXECUTE ON FUNCTION aviation.claim_supplier_follow_ups(integer), '
                || 'aviation.record_supplier_follow_up_draft(text, text) TO %I', role_name);
        END IF;
    END LOOP;
END
$$;
