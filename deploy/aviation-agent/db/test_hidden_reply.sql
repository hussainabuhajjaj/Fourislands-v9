-- 080: a supplier reply the agent could not handle stays the board's next step after later mail on the deal.
BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    rfq bigint;
    wanted text;
    step text;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT id INTO STRICT rfq FROM rfqs WHERE deal_id = fixture.id;
    UPDATE deals SET status = 'sourcing', condition = 'NE', alternate_conditions = '{}' WHERE id = fixture.id;
    UPDATE deals SET status = 'rfq_sent' WHERE id = fixture.id;
    DELETE FROM approvals WHERE deal_id = fixture.id;
    DELETE FROM supplier_quotes WHERE rfq_id = rfq;
    UPDATE rfqs SET status = 'sent', sent_at = now() - interval '5 days' WHERE id = rfq;
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed)
    VALUES ('hr-1', 't-hr', 'supplier_mail', fixture.id, true), ('hr-2', 't-hr', 'supplier_mail', fixture.id, true);
    INSERT INTO supplier_reply_reviews (gmail_id, deal_id, rfq_id, outcome, note, reviewed_at)
    VALUES ('hr-1', fixture.id, rfq, 'needs_review', 'Please make your offer.', now() - interval '2 days');
    SELECT 'You: check the reply from ' || c.company || ' on RFQ ' || rfq || ' (' || to_char(now() - interval '2 days', 'FMDD Mon') || ')'
    INTO STRICT wanted FROM rfqs r JOIN contacts c ON c.id = r.supplier_id WHERE r.id = rfq;

    -- Deal 28: the buyer refuses another supplier's condition after the reply.
    INSERT INTO buyer_condition_questions (deal_id, conditions, reminder, gmail_draft_id, asked_at, answer, answered_at)
    VALUES (fixture.id, '{OH}', false, 'hr-q', now() - interval '3 days', 'no', now());
    INSERT INTO audit_log (deal_id, actor, action, occurred_at)
    VALUES (fixture.id, 'agent:buyer-context', 'buyer_condition_answered', now() + interval '1 second');
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step = wanted, step;

    -- A drafted answer, a newer reply, a closed RFQ or 3 days end it.
    UPDATE supplier_reply_reviews SET follow_up_draft_id = 'hr-d' WHERE gmail_id = 'hr-1';
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step LIKE 'Agent: the buyer accepts NE only%', 'answered: ' || step;
    UPDATE supplier_reply_reviews SET follow_up_draft_id = NULL WHERE gmail_id = 'hr-1';
    INSERT INTO supplier_reply_reviews (gmail_id, deal_id, rfq_id, outcome, reviewed_at)
    VALUES ('hr-2', fixture.id, rfq, 'quote_needs_review', now() - interval '1 day');
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step IS DISTINCT FROM wanted, 'newer reply';
    DELETE FROM supplier_reply_reviews WHERE gmail_id = 'hr-2';
    UPDATE rfqs SET status = 'no_bid' WHERE id = rfq;
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step IS DISTINCT FROM wanted, 'closed RFQ';
    UPDATE rfqs SET status = 'sent' WHERE id = rfq;
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step = wanted, step;
    UPDATE supplier_reply_reviews SET reviewed_at = now() - interval '3 days' WHERE gmail_id = 'hr-1';
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step IS DISTINCT FROM wanted, 'three days';
END
$$;

ROLLBACK;
\echo 'Hidden supplier reply verified.'
