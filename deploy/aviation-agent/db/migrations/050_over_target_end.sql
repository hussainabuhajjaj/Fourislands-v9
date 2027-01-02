-- How an over-target deal ends (decided 10 December 2026). 047 rejects offers above what the buyer's target allows and
-- runs up to 2 agent searches. When both searches are over and no RFQ or found supplier is still pending, the agent
-- waives the target: the offers are un-rejected and the existing auto quote (044) prices the cheapest clean one with
-- the margin rules into a buyer quote draft for the operator's approval. A deal quoted that way with no buyer email
-- for 7 days after it was quoted is closed as lost. The operator can close any open deal as lost from the panel,
-- and the agent board shows each deal's actual next step and who owns it.
ALTER TABLE aviation.deals ADD COLUMN target_waived_at timestamptz;

DO $migration$
DECLARE
    rule constant text := $rule$
    -- 050: both agent searches over, nothing within the target and nothing pending: quote the buyer our best price.
    WITH exhausted AS (
        SELECT d.id FROM deals d
        WHERE d.status = 'quotes_received' AND d.buyer_target_unit_price IS NOT NULL AND d.target_waived_at IS NULL
          AND NOT EXISTS (SELECT FROM customer_quotes cq WHERE cq.deal_id = d.id)
          AND NOT EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id AND (
                  (r.status = 'draft' AND r.sent_at IS NULL)
                  OR (r.status = 'sent' AND r.sent_at > now() - make_interval(days => greatest(quiet_days, 1))
                      AND NOT EXISTS (SELECT FROM supplier_quotes q WHERE q.rfq_id = r.id))))
          AND EXISTS (SELECT FROM rfqs r JOIN supplier_quotes q ON q.rfq_id = r.id
                      WHERE r.deal_id = d.id AND 'over_buyer_target' = ANY (q.review_reasons))
          AND NOT EXISTS (SELECT FROM rfqs r JOIN supplier_quotes q ON q.rfq_id = r.id
                          WHERE r.deal_id = d.id AND NOT 'over_buyer_target' = ANY (q.review_reasons))
          AND (SELECT count(*) FROM supplier_searches x WHERE x.deal_id = d.id
               AND x.requested_by = 'agent:supplier_finder' AND x.status IN ('done', 'failed')) >= 2
          AND NOT EXISTS (SELECT FROM supplier_searches x WHERE x.deal_id = d.id AND x.status IN ('queued', 'claimed'))
          -- A supplier the agent found still waits on the operator's approval.
          AND NOT EXISTS (SELECT FROM deal_supplier_listings l WHERE l.deal_id = d.id AND l.found_by IS NOT NULL
                          AND NOT EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id AND r.supplier_id = l.supplier_id))
        FOR UPDATE OF d SKIP LOCKED
    ), waived AS (
        UPDATE deals d SET target_waived_at = now() FROM exhausted e WHERE d.id = e.id RETURNING d.id
    ), released AS (
        UPDATE supplier_quotes q SET review_reasons = array_remove(q.review_reasons, 'over_buyer_target')
        FROM rfqs r JOIN waived w ON w.id = r.deal_id
        WHERE q.rfq_id = r.id AND 'over_buyer_target' = ANY (q.review_reasons)
        RETURNING r.deal_id
    )
    INSERT INTO audit_log (deal_id, actor, action, output)
    SELECT w.id, 'agent:supplier_finder', 'buyer_target_waived',
        jsonb_build_object('offers_released', (SELECT count(*) FROM released x WHERE x.deal_id = w.id),
            'next', 'buyer quote at our best price for approval')
    FROM waived w;

    -- 050: our best-price quote got no buyer email for 7 days: the deal is lost.
    WITH quiet AS (
        SELECT d.id, q.at FROM deals d
        CROSS JOIN LATERAL (SELECT max(l.occurred_at) AS at FROM audit_log l WHERE l.deal_id = d.id
                            AND l.action = 'deal_status_changed' AND l.output->>'to' = 'quoted') q
        WHERE d.status = 'quoted' AND d.target_waived_at IS NOT NULL AND q.at < now() - interval '7 days'
          AND NOT EXISTS (SELECT FROM email_messages m WHERE m.deal_id = d.id AND m.category = 'buyer_mail'
                          AND m.received_at > q.at)
        FOR UPDATE OF d SKIP LOCKED
    ), closed AS (
        UPDATE deals d SET status = 'lost' FROM quiet q WHERE d.id = q.id RETURNING d.id, q.at
    )
    INSERT INTO audit_log (deal_id, actor, action, output)
    SELECT c.id, 'agent:supplier_finder', 'deal_closed_lost',
        jsonb_build_object('reason', 'no buyer reply 7 days after our best-price quote', 'quoted_at', c.at)
    FROM closed c;

    RETURN QUERY$rule$;
    edits constant text[][] := ARRAY[
        -- 047 rejects nothing more once the target is waived.
        ['aviation.claim_supplier_searches(integer,integer)',
         'WHERE d.status = ''quotes_received'' AND d.buyer_target_unit_price IS NOT NULL
          AND NOT EXISTS',
         'WHERE d.status = ''quotes_received'' AND d.buyer_target_unit_price IS NOT NULL AND d.target_waived_at IS NULL
          AND NOT EXISTS'],
        ['aviation.claim_supplier_searches(integer,integer)', '
    RETURN QUERY', rule],
        ['aviation.claim_auto_buyer_quotes(integer)', 'AND (d.buyer_target_currency IS DISTINCT FROM q.currency',
         'AND (d.target_waived_at IS NOT NULL OR d.buyer_target_currency IS DISTINCT FROM q.currency']
    ];
    i integer;
    fn regprocedure;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        IF fn IS DISTINCT FROM edits[i][1]::regprocedure THEN
            fn := edits[i][1]::regprocedure;
            def := pg_get_functiondef(fn);
        END IF;
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '050: % does not contain % exactly once', fn, edits[i][2];
        END IF;
        def := replace(def, edits[i][2], edits[i][3]);
        IF i = array_length(edits, 1) OR edits[i + 1][1]::regprocedure <> fn THEN
            EXECUTE def;
        END IF;
    END LOOP;
END
$migration$;

-- The operator closes a deal as lost (the buyer said no, or it cannot be supplied). Admins only, audited.
CREATE FUNCTION aviation.close_deal_lost(target_deal bigint, reason text, actor text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
BEGIN
    IF actor IS NULL OR actor !~ '^admin:[1-9][0-9]*$' THEN RETURN NULL; END IF;
    UPDATE deals SET status = 'lost'
    WHERE id = target_deal AND status IN ('new', 'needs_review', 'sourcing', 'rfq_sent', 'quotes_received', 'quoted');
    IF NOT FOUND THEN RETURN NULL; END IF;
    INSERT INTO audit_log (deal_id, actor, action, output)
    VALUES (target_deal, actor, 'deal_closed_lost', jsonb_build_object('reason', left(nullif(btrim(reason), ''), 300)));
    RETURN target_deal;
END
$$;

-- The board's next step comes from the deal itself; NULL falls back to the stage's usual step in the panel.
DROP FUNCTION aviation.panel_agent_board();
CREATE FUNCTION aviation.panel_agent_board()
RETURNS TABLE (id bigint, part_number text, buyer_company text, status text,
    last_action text, last_actor text, last_at timestamptz, pending_approvals bigint, next_step text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT d.id, coalesce(p.aliases[1], p.part_number), c.company, d.status::text,
        a.action, a.actor, a.occurred_at, w.waiting,
        CASE
            WHEN w.waiting > 0 THEN 'You: approve or reject the waiting draft'
            WHEN a.action ~ 'needs_review' THEN 'You: check the flagged message (last action)'
            WHEN d.status = 'quotes_received' AND EXISTS (
                    SELECT FROM deal_supplier_listings l WHERE l.deal_id = d.id AND l.found_by IS NOT NULL
                      AND NOT EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id AND r.supplier_id = l.supplier_id))
                THEN 'You: approve or remove the suppliers the agent found'
            WHEN d.status = 'quotes_received' AND d.target_waived_at IS NOT NULL
                THEN 'Agent: no offer meets the buyer''s target; quoting our best price'
            WHEN d.status = 'quotes_received' AND EXISTS (
                    SELECT FROM supplier_searches x WHERE x.deal_id = d.id AND x.status IN ('queued', 'claimed'))
                THEN 'Agent: searching for suppliers under the buyer''s target'
            WHEN d.status = 'quoted' AND d.target_waived_at IS NOT NULL
                THEN 'Buyer: answer our best price; the agent closes the deal as lost after 7 days without a reply'
        END
    FROM deals d JOIN contacts c ON c.id = d.buyer_id JOIN parts p ON p.id = d.part_id
    LEFT JOIN LATERAL (
        SELECT l.action, l.actor, l.occurred_at FROM audit_log l
        WHERE l.deal_id = d.id ORDER BY l.occurred_at DESC, l.id DESC LIMIT 1
    ) a ON true
    CROSS JOIN LATERAL (SELECT count(*) AS waiting FROM approvals x WHERE x.deal_id = d.id AND x.status = 'pending') w
    WHERE d.status NOT IN ('delivered', 'lost', 'cancelled')
    ORDER BY a.occurred_at DESC NULLS LAST, d.id DESC LIMIT 200;
$$;

REVOKE ALL ON FUNCTION aviation.panel_agent_board(), aviation.close_deal_lost(bigint, text, text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_agent_board(), aviation.close_deal_lost(bigint, text, text) TO aviation_quote;
    END IF;
END
$$;
