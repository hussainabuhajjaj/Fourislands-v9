-- The operator approves the buyer quote and the agent does the rest (decided 16 December 2026): Invoice Ninja quote,
-- PDF email to the buyer, sent status here and in Invoice Ninja. Until now each of those was a separate click.
-- A supplier's note or a colleague's address no longer holds an offer: the operator sees the note when approving.
ALTER TABLE aviation.customer_quotes
    ADD COLUMN agent_claimed_at timestamptz,
    ADD COLUMN agent_attempts integer NOT NULL DEFAULT 0,
    ADD COLUMN invoice_ninja_sent_at timestamptz;
UPDATE aviation.customer_quotes SET invoice_ninja_sent_at = now() WHERE status <> 'draft';

-- step is the Laravel endpoint: export (Invoice Ninja quote and email draft) or mark-sent; at most 5 tries each.
CREATE FUNCTION aviation.claim_customer_quote_steps(batch integer)
RETURNS TABLE (quote_id bigint, step text)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    UPDATE customer_quotes q SET agent_claimed_at = now(), agent_attempts = q.agent_attempts + 1,
        -- A draft that was never recorded is never sent, so a failed Gmail step may start again.
        gmail_claimed_at = CASE WHEN q.gmail_draft_id IS NOT NULL THEN q.gmail_claimed_at END
    WHERE q.id IN (
        SELECT x.id FROM customer_quotes x JOIN deals d ON d.id = x.deal_id
        WHERE (SELECT c.mode FROM aviation.agent_control() c) IN ('draft', 'send')
          AND x.export_approved_at IS NOT NULL AND x.agent_attempts < 5
          AND (x.agent_claimed_at IS NULL OR x.agent_claimed_at < now() - interval '15 minutes')
          AND ((x.status = 'draft' AND x.gmail_draft_id IS NULL AND d.status IN ('quotes_received', 'quoted')
                -- A newer approved version replaces this one.
                AND NOT EXISTS (SELECT FROM customer_quotes n WHERE n.deal_id = x.deal_id AND n.version > x.version
                                AND n.export_approved_at IS NOT NULL))
            OR (x.status = 'sent' AND x.invoice_ninja_quote_id IS NOT NULL AND x.invoice_ninja_sent_at IS NULL))
        ORDER BY x.id LIMIT least(greatest(batch, 1), 10) FOR UPDATE OF x SKIP LOCKED)
    RETURNING q.id, CASE WHEN q.status = 'draft' THEN 'export' ELSE 'mark-sent' END;
$$;

-- Laravel's role reads no tables: what it needs to map an approved quote's buyer to an Invoice Ninja client.
CREATE FUNCTION aviation.approved_quote_target(target_quote bigint)
RETURNS TABLE (deal_id bigint, currency text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT q.deal_id, q.currency FROM customer_quotes q WHERE q.id = target_quote AND q.export_approved_at IS NOT NULL;
$$;

CREATE FUNCTION aviation.customer_quote_to_mark_sent(target_quote bigint)
RETURNS TABLE (invoice_ninja_quote_id text, client_id text, quote_number text, price text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT q.invoice_ninja_quote_id, m.client_id, 'FI-' || q.deal_id || '-V' || q.version, q.price::text
    FROM customer_quotes q JOIN deals d ON d.id = q.deal_id
    JOIN invoice_ninja_clients m ON m.buyer_id = d.buyer_id AND m.currency = q.currency
    WHERE q.id = target_quote AND q.status = 'sent' AND q.invoice_ninja_quote_id IS NOT NULL AND q.invoice_ninja_sent_at IS NULL;
$$;

CREATE FUNCTION aviation.record_customer_quote_marked_sent(target_quote bigint)
RETURNS bigint
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    UPDATE customer_quotes SET invoice_ninja_sent_at = now()
    WHERE id = target_quote AND status = 'sent' AND invoice_ninja_sent_at IS NULL RETURNING id;
$$;

-- Same as 010, except the email needs no second approval: whoever approved this quote version approved sending it.
CREATE OR REPLACE FUNCTION aviation.record_customer_quote_gmail(target_quote bigint, external_draft_id text)
RETURNS bigint
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH recorded AS (
        UPDATE customer_quotes SET gmail_draft_id = external_draft_id
        WHERE id = target_quote AND gmail_claimed_at IS NOT NULL AND export_approved_at IS NOT NULL
          AND external_draft_id ~ '^[A-Za-z0-9_-]{1,128}$' AND gmail_draft_id IS NULL
        RETURNING id, deal_id, export_approved_by
    ), queued AS (
        INSERT INTO approvals (deal_id, message_type, gmail_draft_id, status, decided_at, decided_by)
        SELECT deal_id, 'customer_quote', external_draft_id, 'approved', now(), export_approved_by FROM recorded
    )
    SELECT id FROM recorded
    UNION ALL
    SELECT id FROM customer_quotes WHERE id = target_quote AND gmail_draft_id = external_draft_id;
$$;

DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.record_approval_send(bigint,text,text)', '    RETURN recorded.id;',
         '    IF message_id IS NOT NULL AND recorded.message_type = ''customer_quote'' THEN
        UPDATE customer_quotes SET status = ''sent'', agent_claimed_at = NULL, agent_attempts = 0
        WHERE gmail_draft_id = recorded.gmail_draft_id AND deal_id = recorded.deal_id AND status = ''draft'';
        IF FOUND THEN
            UPDATE deals SET status = ''quoted'' WHERE id = recorded.deal_id AND status = ''quotes_received'';
            INSERT INTO audit_log(deal_id, actor, action, input)
            VALUES (recorded.deal_id, ''agent:sender'', ''buyer_quote_sent'', jsonb_build_object(''gmail_message_id'', message_id));
        END IF;
    END IF;
    RETURN recorded.id;', '1'],
        ['aviation.panel_agent_board()', 'CROSS JOIN LATERAL (SELECT count(*) AS waiting',
         'LEFT JOIN LATERAL (
        SELECT q.*, s.supplier_note FROM customer_quotes q LEFT JOIN supplier_quotes s ON s.id = q.supplier_quote_id
        WHERE q.deal_id = d.id AND q.status = ''draft'' AND NOT EXISTS (
            SELECT FROM customer_quotes n WHERE n.deal_id = q.deal_id AND n.version > q.version)
    ) cq ON true
    LEFT JOIN LATERAL (
        SELECT coalesce(substr(s.auto_quote_result, 9), ''no margin rule for this buyer in '' || s.currency) AS reason
        FROM supplier_quotes s JOIN rfqs r ON r.id = s.rfq_id
        WHERE r.deal_id = d.id AND (s.auto_quote_result LIKE ''failed: %'' OR (s.auto_quote_result IS NULL
            AND cardinality(s.review_reasons) = 0 AND aviation.quote_margin_input(d.id, s.id, s.currency, 2)->''rules'' = ''[]''))
        ORDER BY s.id DESC LIMIT 1
    ) f ON true
    CROSS JOIN LATERAL (SELECT count(*) AS waiting', '1'],
        ['aviation.panel_agent_board()', 'THEN ''You: approve or reject the waiting draft''',
         'THEN ''You: approve or reject the waiting draft''
            WHEN d.status IN (''quotes_received'', ''quoted'') AND cq.id IS NOT NULL THEN CASE
                WHEN cq.export_approved_at IS NULL THEN ''You: approve buyer quote V'' || cq.version || '' ('' || cq.currency || '' ''
                    || cq.price || coalesce(''; supplier says: '' || cq.supplier_note, '''') || '')''
                WHEN cq.gmail_draft_id IS NULL AND cq.agent_attempts >= 5
                    THEN ''You: the approved quote could not be issued; check it in Invoice Ninja''
                WHEN EXISTS (SELECT FROM aviation.panel_failed_sends(d.id)) THEN ''You: an email could not be sent; the timeline says why''
                ELSE ''Agent: sending the approved quote to the buyer'' END
            WHEN d.status = ''quotes_received'' AND NOT EXISTS (SELECT FROM customer_quotes z WHERE z.deal_id = d.id) AND f.reason IS NOT NULL
                THEN ''You: the agent could not price the offer ('' || f.reason || '')''', '1'],
        -- Each offer is tried once, so one without a margin rule waits for the rule instead of failing for good.
        ['aviation.claim_auto_buyer_quotes(integer)', 'aviation.quote_margin_input(d.id, q.id, q.currency, 2) IS NOT NULL',
         'aviation.quote_margin_input(d.id, q.id, q.currency, 2)->''rules'' <> ''[]''', '1'],
        ['aviation.record_supplier_reply_reading(text,text,text,jsonb,text)',
         'IF remark IS NOT NULL THEN reasons := array_append(reasons, ''supplier_note''); END IF;', '', '2'],
        ['aviation.record_supplier_reply_reading(text,text,text,jsonb,text)',
         'IF target_rfq IS NOT NULL THEN reasons := array_append(reasons, ''colleague_address''); END IF;', '', '1']
    ];
    i integer;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> edits[i][4]::integer + 1 THEN
            RAISE EXCEPTION '061: % does not contain % exactly % time(s)', edits[i][1], edits[i][2], edits[i][4];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;

REVOKE ALL ON FUNCTION aviation.claim_customer_quote_steps(integer), aviation.approved_quote_target(bigint), aviation.customer_quote_to_mark_sent(bigint),
    aviation.record_customer_quote_marked_sent(bigint) FROM PUBLIC;
DO $$
DECLARE role_name text;
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.approved_quote_target(bigint), aviation.customer_quote_to_mark_sent(bigint), aviation.record_customer_quote_marked_sent(bigint) TO aviation_quote;
    END IF;
    FOREACH role_name IN ARRAY ARRAY['aviation_sourcing', 'aviation_intake'] LOOP
        IF EXISTS (SELECT FROM pg_roles WHERE rolname = role_name) THEN
            EXECUTE format('GRANT EXECUTE ON FUNCTION aviation.claim_customer_quote_steps(integer) TO %I', role_name);
        END IF;
    END LOOP;
END
$$;
