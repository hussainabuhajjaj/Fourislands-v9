-- The agent answers a supplier's question itself (decided 16 December 2026; case: "is NE also acceptable?" on RFQ 31).
-- The reader only names what is asked; every answer is a fact of the deal, written here, never by the AI, and promises
-- nothing. A question the deal cannot answer stays with the operator. The reply uses the supplier_follow_up queue.
ALTER TABLE aviation.supplier_reply_reviews ADD COLUMN asks text[] NOT NULL DEFAULT '{}'
    CHECK (asks <@ ARRAY['condition', 'quantity', 'certificates', 'aircraft', 'part_number', 'other']);

CREATE FUNCTION aviation.supplier_question_answers(target_gmail text)
RETURNS TABLE (topic text, line text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT a.topic, a.line
    FROM supplier_reply_reviews v JOIN rfqs r ON r.id = v.rfq_id JOIN deals d ON d.id = r.deal_id JOIN parts p ON p.id = d.part_id
    CROSS JOIN LATERAL (VALUES
        (1, 'part_number', 'The part number is ' || coalesce(p.aliases[1], p.part_number) || '.'),
        (2, 'condition', 'We need condition ' || d.condition || CASE WHEN cardinality(d.alternate_conditions) > 0
            THEN ' (also acceptable: ' || array_to_string(d.alternate_conditions, ', ') || ').'
            ELSE '. If you can also offer another condition, please quote it separately and we will check whether it is acceptable.' END),
        (3, 'quantity', 'We need a quantity of ' || d.qty || '. If you can supply only part of it, please quote the quantity you have.'),
        (4, 'certificates', 'Required documents: ' || coalesce(nullif(array_to_string(d.certs_required, ', '), ''), 'certificates and traceability') || '.'),
        (5, 'aircraft', 'The parts are for a ' || d.aircraft || '.')
    ) a (position, topic, line)
    WHERE v.gmail_id = target_gmail AND v.quote_id IS NULL AND a.topic = ANY (v.asks) AND a.line IS NOT NULL
    ORDER BY a.position;
$$;

-- NULL when the deal answers none of the questions: nothing is sent.
CREATE FUNCTION aviation.supplier_question_body(target_gmail text)
RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT concat_ws(E'\n',
        'Hello,', '',
        'Thank you for your reply on part number ' || coalesce(p.aliases[1], p.part_number) || ' (RFQ ' || r.id || ').', '',
        known.lines,
        CASE WHEN cardinality(v.asks) > known.answered THEN 'We will come back to you separately on your other question.' END,
        '',
        'Please send us your price per unit, the quantity you can supply, condition, certificates, lead time and how long your quote is valid.',
        E'\n' || (SELECT signature FROM agent_controls WHERE id = 1))
    FROM supplier_reply_reviews v JOIN rfqs r ON r.id = v.rfq_id JOIN deals d ON d.id = r.deal_id JOIN parts p ON p.id = d.part_id
    CROSS JOIN LATERAL (SELECT string_agg(a.line, E'\n') AS lines, count(*) AS answered FROM aviation.supplier_question_answers(v.gmail_id) a) known
    WHERE v.gmail_id = target_gmail AND known.answered > 0;
$$;

-- Same as 039, plus questions: at most 3 answers per RFQ, so two automatic mailboxes cannot write to each other forever.
CREATE OR REPLACE FUNCTION aviation.claim_supplier_follow_ups(batch integer)
RETURNS TABLE (gmail_id text, deal_id bigint, body text)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH claimed AS (
        UPDATE supplier_reply_reviews v SET follow_up_claimed_at = now()
        WHERE v.gmail_id IN (
            SELECT x.gmail_id FROM supplier_reply_reviews x
            LEFT JOIN supplier_quotes q ON q.id = x.quote_id
            JOIN rfqs r ON r.id = coalesce(q.rfq_id, x.rfq_id) JOIN deals d ON d.id = r.deal_id
            WHERE x.follow_up_draft_id IS NULL
              AND ((x.outcome IN ('quote', 'quote_needs_review') AND q.id IS NOT NULL)
                OR (x.outcome = 'needs_review' AND aviation.supplier_question_body(x.gmail_id) IS NOT NULL
                    AND (SELECT count(*) FROM supplier_reply_reviews a WHERE a.rfq_id = x.rfq_id
                           AND a.outcome = 'needs_review' AND a.follow_up_draft_id IS NOT NULL) < 3))
              AND (x.follow_up_claimed_at IS NULL OR x.follow_up_claimed_at < now() - interval '15 minutes')
              AND (SELECT c.mode FROM aviation.agent_control() c) IN ('draft', 'send')
              AND d.status IN ('rfq_sent', 'quotes_received') AND r.status IN ('sent', 'quoted')
            ORDER BY x.gmail_id LIMIT least(greatest(batch, 1), 10) FOR UPDATE OF x SKIP LOCKED)
        RETURNING v.gmail_id, v.deal_id, v.quote_id
    )
    SELECT c.gmail_id, c.deal_id, CASE WHEN c.quote_id IS NULL THEN aviation.supplier_question_body(c.gmail_id)
        ELSE aviation.supplier_follow_up_body(c.gmail_id) END FROM claimed c;
$$;

DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.record_supplier_reply_reading(text,text,text,jsonb,text)', 'note = left(remark, 300), reviewed_at = now()',
         'note = left(remark, 300), reviewed_at = now(),
        asks = CASE WHEN result = ''needs_review'' AND jsonb_typeof(reply->''questions'') = ''array'' THEN ARRAY(
            SELECT DISTINCT t FROM jsonb_array_elements_text(reply->''questions'') t
            WHERE t IN (''condition'', ''quantity'', ''certificates'', ''aircraft'', ''part_number'', ''other'')) ELSE ''{}'' END'],
        -- What the deal could not answer goes back to the operator after the draft is logged.
        ['aviation.record_supplier_follow_up_draft(text,text)', '    RETURN queued;',
         '    IF cardinality(review.asks) > (SELECT count(*) FROM aviation.supplier_question_answers(target_gmail)) THEN
        INSERT INTO audit_log (deal_id, actor, action, input, output)
        VALUES (review.deal_id, ''agent:supplier-replies'', ''supplier_reply_needs_review'', jsonb_build_object(''gmail_id'', target_gmail),
            jsonb_build_object(''note'', ''partly answered; the supplier also asks: '' || coalesce(review.note, ''see the email'')));
    END IF;
    RETURN queued;'],
        -- Sending the partial answer must not hide that.
        ['aviation.panel_agent_board()', '(''supplier_rfq_sent'', ''deal_status_changed'')',
         '(''supplier_rfq_sent'', ''deal_status_changed'', ''approval_approved'', ''message_sent'')']
    ];
    i integer;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '060: % does not contain % exactly once', edits[i][1], edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;

REVOKE ALL ON FUNCTION aviation.supplier_question_answers(text), aviation.supplier_question_body(text) FROM PUBLIC;
