-- A supplier who never answers left no trace on the deal, and RFQs sent by hand were never chased because their Gmail
-- message is in the audit log (059), not on the approval (16 December 2026: 16 of the open RFQs). Both are chased now;
-- after two chases, or when no email is known to reply to, 3 more quiet days are recorded once as "no answer".
-- So is a supplier who replied without a price and then went silent. The RFQ stays open, so a late reply is still read.
CREATE FUNCTION aviation.rfq_sent_message(target_rfq bigint)
RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT coalesce(
        (SELECT a.gmail_message_id FROM rfqs r JOIN approvals a ON a.gmail_draft_id = r.gmail_draft_id AND a.message_type = 'supplier_rfq'
         WHERE r.id = target_rfq),
        (SELECT l.input->>'gmail_id' FROM rfqs r JOIN audit_log l ON l.deal_id = r.deal_id
         WHERE r.id = target_rfq AND l.action = 'supplier_rfq_sent' AND l.input->>'rfq_id' = r.id::text
         ORDER BY l.id DESC LIMIT 1));
$$;

CREATE FUNCTION aviation.record_unanswered_rfqs()
RETURNS bigint
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH recorded AS (
        INSERT INTO audit_log (deal_id, actor, action, input, output)
        SELECT r.deal_id, 'agent:supplier-replies', 'supplier_no_answer', jsonb_build_object('rfq_id', r.id),
            jsonb_build_object('note', 'RFQ ' || r.id || ': no ' || CASE WHEN v.last_reply IS NULL THEN 'answer' ELSE 'price' END
                || ' from ' || c.email || ' after ' || r.follow_up_count || ' reminder(s)')
        FROM rfqs r JOIN deals d ON d.id = r.deal_id JOIN contacts c ON c.id = r.supplier_id
        CROSS JOIN LATERAL (SELECT max(x.reviewed_at) AS last_reply FROM supplier_reply_reviews x WHERE x.rfq_id = r.id) v
        WHERE r.status = 'sent' AND d.status IN ('rfq_sent', 'quotes_received')
          AND greatest(coalesce(r.last_follow_up_at, r.sent_at), v.last_reply) <= now() - interval '3 days'
          AND (r.follow_up_count >= 2 OR aviation.rfq_sent_message(r.id) IS NULL OR v.last_reply IS NOT NULL)
          AND (SELECT m.mode FROM aviation.agent_control() m) IN ('draft', 'send')
          AND NOT EXISTS (SELECT FROM supplier_quotes q WHERE q.rfq_id = r.id)
          AND NOT EXISTS (SELECT FROM approvals p WHERE p.deal_id = r.deal_id AND p.message_type = 'supplier_chase' AND p.status = 'pending')
          AND NOT EXISTS (SELECT FROM audit_log l WHERE l.deal_id = r.deal_id AND l.action = 'supplier_no_answer'
                          AND l.input->>'rfq_id' = r.id::text)
        RETURNING 1)
    SELECT count(*) FROM recorded;
$$;

DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.claim_supplier_chases(integer)', 'a.gmail_message_id IS NOT NULL', 'aviation.rfq_sent_message(x.id) IS NOT NULL
              AND NOT EXISTS (SELECT FROM audit_log l WHERE l.deal_id = x.deal_id AND l.action = ''supplier_no_answer''
                              AND l.input->>''rfq_id'' = x.id::text)'],
        ['aviation.claim_supplier_chases(integer)', 's.email, a.gmail_message_id', 's.email, aviation.rfq_sent_message(c.id)'],
        -- The hourly chase run also records who never answered.
        ['aviation.claim_supplier_chases(integer)', '    WITH claimed AS (', '    SELECT aviation.record_unanswered_rfqs();
    WITH claimed AS ('],
        -- The record must not hide a message the operator still has to check.
        ['aviation.panel_agent_board()', '''approval_approved'', ''message_sent'')', '''approval_approved'', ''message_sent'', ''supplier_no_answer'')'],
        ['aviation.panel_agent_board()', 'WHEN d.status = ''quotes_received'' AND d.target_waived_at IS NOT NULL',
         'WHEN d.status = ''rfq_sent''
                AND EXISTS (SELECT FROM audit_log l WHERE l.deal_id = d.id AND l.action = ''supplier_no_answer'')
                AND NOT EXISTS (SELECT FROM supplier_searches x WHERE x.deal_id = d.id AND x.status IN (''queued'', ''claimed''))
                AND NOT EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id AND r.status NOT IN (''no_bid'', ''out_of_stock'')
                    AND NOT EXISTS (SELECT FROM audit_log l WHERE l.deal_id = d.id AND l.action = ''supplier_no_answer''
                                    AND l.input->>''rfq_id'' = r.id::text))
                THEN ''You: no supplier answered; add another supplier or close the deal''
            WHEN d.status = ''quotes_received'' AND d.target_waived_at IS NOT NULL']
    ];
    i integer;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '063: % does not contain % exactly once', edits[i][1], edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;

REVOKE ALL ON FUNCTION aviation.rfq_sent_message(bigint), aviation.record_unanswered_rfqs() FROM PUBLIC;
