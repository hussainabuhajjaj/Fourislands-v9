-- 082: a supplier that repeats its offer without settling anything is not asked the same again; the operator checks it.
BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    rfq bigint;
    wanted text;
    step text;
    k text;
    offer constant jsonb := '{"outcome":"quote","price":"29806.02","currency":"USD","price_basis":null,"condition":"NE","certificates":[]}';
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT id INTO STRICT rfq FROM rfqs WHERE deal_id = fixture.id;
    UPDATE deals SET status = 'sourcing', condition = 'AR', alternate_conditions = '{}' WHERE id = fixture.id;
    UPDATE deals SET status = 'rfq_sent' WHERE id = fixture.id;
    DELETE FROM approvals WHERE deal_id = fixture.id;
    UPDATE rfqs SET status = 'sent', sent_at = now() WHERE id = rfq;
    PERFORM aviation.set_agent_control('draft', NULL, 'admin:1');
    PERFORM aviation.set_agent_send_policy('{supplier_follow_up}', '{}', 'admin:1');
    INSERT INTO buyer_condition_questions (deal_id, conditions, reminder, gmail_draft_id, asked_at, answer, answered_at)
    VALUES (fixture.id, '{OH}', false, 'rf-q', now(), 'no', now());
    SELECT 'You: check the reply from ' || c.company || ' on RFQ ' || rfq || ' (' || to_char(now(), 'FMDD Mon') || ')'
    INTO STRICT wanted FROM rfqs r JOIN contacts c ON c.id = r.supplier_id WHERE r.id = rfq;

    -- First offer: asked once, and the board waits for the supplier.
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed) VALUES ('rf-1', 't-rf-1', 'supplier_mail', fixture.id, true);
    PERFORM aviation.claim_supplier_replies(10);
    ASSERT aviation.record_supplier_reply_reading('rf-1', 't-rf-1', 'supplier@example.test', offer, NULL) = 'quote_needs_review';
    ASSERT EXISTS (SELECT FROM aviation.claim_supplier_follow_ups(10) f WHERE f.gmail_id = 'rf-1');
    ASSERT aviation.record_supplier_follow_up_draft('rf-1', 'rf-d1') IS NOT NULL;
    UPDATE approvals SET sent_at = now() WHERE gmail_draft_id = 'rf-d1';
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step LIKE 'Agent: %waiting for the supplier%', step;
    -- A possible repair or exchange is the operator's to check at once.
    UPDATE supplier_quotes SET supplier_note = 'May be a repair or exchange offer, not a sale: check the email.' WHERE raw_email_id = 'rf-1';
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step = wanted, 'repair or exchange: ' || step;
    UPDATE supplier_quotes SET supplier_note = NULL WHERE raw_email_id = 'rf-1';

    -- The same offer again; then a new price and a settled point.
    FOREACH k IN ARRAY ARRAY['rf-same', 'rf-price', 'rf-settled'] LOOP
        INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed) VALUES (k, 't-' || k, 'supplier_mail', fixture.id, true);
        PERFORM aviation.claim_supplier_replies(10);
        ASSERT aviation.record_supplier_reply_reading(k, 't-' || k, 'supplier@example.test', offer || CASE k
            WHEN 'rf-price' THEN '{"price":"25000"}' WHEN 'rf-settled' THEN '{"price_basis":"each"}' ELSE '{}' END::jsonb, NULL) = 'quote_needs_review', k;
        ASSERT EXISTS (SELECT FROM aviation.claim_supplier_follow_ups(10) f WHERE f.gmail_id = k) = (k <> 'rf-same'), k;
        IF k = 'rf-same' THEN
            -- Also when the follow-up already left before 082 (deal 16).
            UPDATE supplier_reply_reviews SET follow_up_draft_id = 'rf-old' WHERE gmail_id = k;
            INSERT INTO audit_log (deal_id, actor, action, occurred_at) VALUES (fixture.id, 'admin:1', 'deal_markup_set', now() + interval '1 second');
            SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
            ASSERT step = wanted, 'repeated: ' || step;
        END IF;
    END LOOP;
END
$$;

ROLLBACK;
\echo 'Repeated follow-up verified.'
