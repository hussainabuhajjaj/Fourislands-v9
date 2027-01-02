-- Decided 27 December 2026: the agents run the whole deal. Buyer quotes and counter-offers up to a limit in USD go out
-- without approval; prices still come from the margin rules only. A deal nobody can supply is searched again, then closed
-- as lost after 14 days without an offer. A NULL limit switches the automatic step off.
ALTER TABLE aviation.agent_controls
    ADD COLUMN auto_quote_limit numeric CHECK (auto_quote_limit > 0),
    ADD COLUMN auto_order_limit numeric CHECK (auto_order_limit > 0);

CREATE FUNCTION aviation.agent_limits()
RETURNS TABLE (quote_limit text, order_limit text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$ SELECT trim_scale(auto_quote_limit)::text, trim_scale(auto_order_limit)::text FROM agent_controls WHERE id = 1 $$;

CREATE FUNCTION aviation.set_agent_limits(quote_limit numeric, order_limit numeric, actor text)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
BEGIN
    IF actor IS NULL OR actor !~ '^admin:[1-9][0-9]*$' OR quote_limit <= 0 OR order_limit <= 0
       OR 'NaN' IN (quote_limit, order_limit) OR 'Infinity' IN (quote_limit, order_limit) THEN RETURN NULL; END IF;
    UPDATE agent_controls c SET auto_quote_limit = quote_limit, auto_order_limit = order_limit
    WHERE c.id = 1 AND (c.auto_quote_limit, c.auto_order_limit) IS DISTINCT FROM (quote_limit, order_limit);
    IF FOUND THEN
        INSERT INTO audit_log (actor, action, output)
        VALUES (actor, 'agent_limits_changed', jsonb_build_object('quote_limit_usd', quote_limit, 'order_limit_usd', order_limit));
    END IF;
    RETURN true;
END
$$;

-- Whether the agent may approve this quote itself. A supplier note about exchange, core, repair or similar changes what
-- the price means, so those wait for the operator.
CREATE FUNCTION aviation.routine_buyer_quote(target_quote bigint)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT EXISTS (
        SELECT FROM customer_quotes q
        JOIN deals d ON d.id = q.deal_id AND d.status IN ('quotes_received', 'quoted')
        JOIN contacts b ON b.id = d.buyer_id AND b.email NOT LIKE '%@email-needed.invalid'
        JOIN supplier_quotes s ON s.id = q.supplier_quote_id AND cardinality(s.review_reasons) = 0
        JOIN agent_controls c ON c.id = 1 AND c.mode = 'send'
        WHERE q.id = target_quote AND q.status = 'draft' AND q.export_approved_at IS NULL
          AND q.currency = 'USD' AND q.price <= c.auto_quote_limit AND q.cost > 0 AND q.price >= q.cost * 1.15
          AND coalesce(s.supplier_note, '') !~* '\m(exchange|core|repair|lease|loan|deposit|prepay|licen[cs]e|itar|as[ -]is|no trace)'
          AND NOT EXISTS (SELECT FROM customer_quotes n WHERE n.deal_id = q.deal_id AND n.version > q.version));
$$;

CREATE FUNCTION aviation.approve_routine_buyer_quotes()
RETURNS bigint
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT count(aviation.approve_panel_buyer_quote(q.deal_id, q.id, 'agent:auto')) FROM customer_quotes q
    WHERE q.status = 'draft' AND q.export_approved_at IS NULL AND aviation.routine_buyer_quote(q.id);
$$;

-- When a deal without any usable offer closes as lost: 14 days after the last RFQ, reminder or email on it, and never
-- counted from before this rule. NULL while the deal has an offer or something of ours still waits to go out.
CREATE FUNCTION aviation.unsourced_close_at(target_deal bigint)
RETURNS timestamptz
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT greatest(timestamptz '2026-12-28 00:00+00', d.created_at,
            (SELECT max(greatest(r.sent_at, r.last_follow_up_at)) FROM rfqs r WHERE r.deal_id = d.id),
            (SELECT max(m.received_at) FROM email_messages m WHERE m.deal_id = d.id)) + interval '14 days'
    FROM deals d
    WHERE d.id = target_deal AND d.status IN ('needs_review', 'sourcing', 'rfq_sent', 'quotes_received')
      AND EXISTS (SELECT FROM supplier_searches s WHERE s.deal_id = d.id)
      AND NOT EXISTS (SELECT FROM supplier_searches s WHERE s.deal_id = d.id AND s.status IN ('queued', 'claimed'))
      AND NOT EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id AND r.status = 'draft')
      AND NOT EXISTS (SELECT FROM approvals a WHERE a.deal_id = d.id AND a.status = 'pending')
      AND NOT EXISTS (SELECT FROM deal_supplier_listings l WHERE l.deal_id = d.id
                      AND NOT EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id AND r.supplier_id = l.supplier_id))
      -- An offer the buyer refused because of its condition is no offer.
      AND NOT EXISTS (SELECT FROM rfqs r JOIN supplier_quotes q ON q.rfq_id = r.id WHERE r.deal_id = d.id
          AND NOT ('condition_not_accepted' = ANY (q.review_reasons) AND EXISTS (SELECT FROM buyer_condition_questions b
              WHERE b.deal_id = d.id AND b.answer = 'no' AND upper(q.condition) = ANY (b.conditions))));
$$;

CREATE FUNCTION aviation.close_unsourced_deals()
RETURNS bigint
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH closed AS (
        UPDATE deals d SET status = 'lost' WHERE aviation.unsourced_close_at(d.id) <= now() RETURNING d.id
    ), logged AS (
        INSERT INTO audit_log (deal_id, actor, action, output)
        SELECT id, 'agent:supplier_finder', 'deal_closed_lost', jsonb_build_object('reason', 'no supplier offer in 14 days') FROM closed
        RETURNING 1
    )
    SELECT count(*) FROM logged;
$$;

REVOKE ALL ON FUNCTION aviation.agent_limits(), aviation.set_agent_limits(numeric, numeric, text), aviation.routine_buyer_quote(bigint),
    aviation.approve_routine_buyer_quotes(), aviation.unsourced_close_at(bigint), aviation.close_unsourced_deals() FROM PUBLIC;

DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.approve_panel_buyer_quote(bigint,bigint,text)', '''^admin:[1-9][0-9]*$''', '''^(admin:[1-9][0-9]*|agent:auto)$'''],
        ['aviation.claim_customer_quote_steps(integer)', 'UPDATE customer_quotes q SET agent_claimed_at',
         'SELECT aviation.approve_routine_buyer_quotes();
    UPDATE customer_quotes q SET agent_claimed_at'],
        ['aviation.next_supplier_search(bigint,integer)', 's.requested_by = ''agent:supplier_finder'') < 2', 's.requested_by = ''agent:supplier_finder'') < 5'],
        ['aviation.claim_supplier_searches(integer,integer)', 'INSERT INTO supplier_searches (deal_id, requested_by)
    SELECT d.id', 'PERFORM aviation.close_unsourced_deals();
    INSERT INTO supplier_searches (deal_id, requested_by)
    SELECT d.id'],
        -- A reminder to a supplier who has since answered no longer matters.
        ['aviation.panel_failed_sends(bigint)', 'WHERE a.deal_id = target_deal AND a.send_error IS NOT NULL',
         'WHERE a.deal_id = target_deal AND a.send_error IS NOT NULL
      AND NOT (a.message_type = ''supplier_chase'' AND EXISTS (SELECT FROM audit_log l JOIN rfqs x ON x.id::text = l.input->>''rfq_id''
          WHERE l.deal_id = a.deal_id AND l.action = ''supplier_chase_drafted'' AND l.output->>''approval_id'' = a.id::text
            AND x.status <> ''sent''))'],
        ['aviation.panel_agent_board()', 'WHEN cq.export_approved_at IS NULL THEN ''You: approve',
         'WHEN cq.export_approved_at IS NULL AND aviation.routine_buyer_quote(cq.id)
                    THEN ''Agent: issuing buyer quote V'' || cq.version || '' ('' || cq.currency || '' '' || cq.price || '')''
                WHEN cq.export_approved_at IS NULL THEN ''You: approve'],
        ['aviation.panel_agent_board()', '''You: the agent found no supplier; add one or close the deal''',
         '''Agent: found no supplier; closing the deal as lost on '' || to_char(aviation.unsourced_close_at(d.id), ''FMDD Mon''),
                    ''You: the agent found no supplier; add one or close the deal'''],
        ['aviation.panel_agent_board()', '''You: the buyer accepts '' ||',
         '''Agent: the buyer accepts '' || d.condition || '' only; closing the deal as lost on '' || to_char(aviation.unsourced_close_at(d.id), ''FMDD Mon''),
                    ''You: the buyer accepts '' ||'],
        ['aviation.panel_agent_board()', '''You: no supplier left to wait for; add another supplier or close the deal''',
         '''Agent: no supplier left to wait for; closing the deal as lost on '' || to_char(aviation.unsourced_close_at(d.id), ''FMDD Mon''),
                    ''You: no supplier left to wait for; add another supplier or close the deal''']
    ];
    i integer;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '071: % does not contain % exactly once', edits[i][1], edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.agent_limits(), aviation.set_agent_limits(numeric, numeric, text) TO aviation_quote;
    END IF;
END
$migration$;

-- Reminders the old recipient list blocked: the last one per silent supplier goes out now (the operator, 27 December 2026).
WITH last_chase AS (
    SELECT DISTINCT ON (r.id) r.id AS rfq, a.id AS approval, a.deal_id, a.send_error
    FROM aviation.audit_log l JOIN aviation.rfqs r ON r.id::text = l.input->>'rfq_id' AND r.deal_id = l.deal_id
    JOIN aviation.approvals a ON a.id::text = l.output->>'approval_id'
    JOIN aviation.deals d ON d.id = r.deal_id AND d.status IN ('rfq_sent', 'quotes_received')
    WHERE l.action = 'supplier_chase_drafted' AND r.status = 'sent'
      AND NOT EXISTS (SELECT FROM aviation.supplier_reply_reviews v WHERE v.rfq_id = r.id)
      AND NOT EXISTS (SELECT FROM aviation.supplier_quotes q WHERE q.rfq_id = r.id)
      AND EXISTS (SELECT FROM aviation.agent_controls c WHERE c.recipient_allowlist = '{}')
    ORDER BY r.id, a.id DESC
), retried AS (
    UPDATE aviation.approvals a SET send_error = NULL, send_claimed_at = NULL FROM last_chase c
    WHERE a.id = c.approval AND a.status = 'approved' AND c.send_error = 'recipient not allowlisted'
    RETURNING a.id, a.deal_id, c.rfq
), waiting AS (
    UPDATE aviation.rfqs r SET last_follow_up_at = now() FROM retried t WHERE r.id = t.rfq
)
INSERT INTO aviation.audit_log (deal_id, actor, action, input)
SELECT deal_id, 'migration:071', 'message_send_retried', jsonb_build_object('approval_id', id, 'message_type', 'supplier_chase', 'rfq_id', rfq) FROM retried;

-- The limits the operator chose.
WITH chosen AS (
    UPDATE aviation.agent_controls SET auto_quote_limit = 10000, auto_order_limit = 10000 WHERE id = 1
    RETURNING auto_quote_limit, auto_order_limit)
INSERT INTO aviation.audit_log (actor, action, output)
SELECT 'migration:071', 'agent_limits_changed', jsonb_build_object('quote_limit_usd', auto_quote_limit, 'order_limit_usd', auto_order_limit) FROM chosen;
