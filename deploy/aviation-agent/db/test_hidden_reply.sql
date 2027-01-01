-- 080: a supplier reply the agent could not handle stays the board's next step after later mail on the deal.
BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    rfq bigint;
    newer bigint;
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
    INSERT INTO supplier_reply_reviews (gmail_id, deal_id, rfq_id, outcome, note, asks, reviewed_at)
    VALUES ('hr-1', fixture.id, rfq, 'needs_review', 'Please make your offer.', '{other}', now() - interval '2 days');
    SELECT 'You: check the reply from ' || c.company || ' on RFQ ' || rfq || ' (' || to_char(now() - interval '2 days', 'FMDD Mon') || ')'
    INTO STRICT wanted FROM rfqs r JOIN contacts c ON c.id = r.supplier_id WHERE r.id = rfq;

    -- Deal 28: the buyer refuses another supplier's condition after the reply.
    INSERT INTO buyer_condition_questions (deal_id, conditions, reminder, gmail_draft_id, asked_at, answer, answered_at)
    VALUES (fixture.id, '{OH}', false, 'hr-q', now() - interval '3 days', 'no', now());
    INSERT INTO audit_log (deal_id, actor, action, occurred_at)
    VALUES (fixture.id, 'agent:buyer-context', 'buyer_condition_answered', now() + interval '1 second');
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step = wanted, step;

    -- A drafted answer, a newer reply or a closed RFQ ends it.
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
    -- 084: an open question outlives the 3 days and the "no answer" record; a reply that asks nothing does not.
    UPDATE supplier_reply_reviews SET reviewed_at = now() - interval '4 days' WHERE gmail_id = 'hr-1';
    INSERT INTO audit_log (deal_id, actor, action, input, occurred_at)
    VALUES (fixture.id, 'agent:supplier-replies', 'supplier_no_answer', jsonb_build_object('rfq_id', rfq), now() + interval '2 seconds');
    ASSERT aviation.rfq_unanswered(rfq);
    wanted := replace(wanted, to_char(now() - interval '2 days', '(FMDD Mon)'), to_char(now() - interval '4 days', '(FMDD Mon)'));
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step = wanted, 'open question: ' || step;
    -- 085: a newer open reply on another RFQ is named before the old question.
    INSERT INTO contacts (company, email, type) VALUES ('Newer Supplier', 'sales@newer.test', 'supplier') RETURNING id INTO newer;
    INSERT INTO rfqs (deal_id, supplier_id, status, sent_at) VALUES (fixture.id, newer, 'sent', now() - interval '2 days') RETURNING id INTO newer;
    INSERT INTO supplier_reply_reviews (gmail_id, deal_id, rfq_id, outcome, note, reviewed_at)
    VALUES ('hr-2', fixture.id, newer, 'needs_review', 'Which certificate?', now() - interval '1 day');
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step LIKE 'You: check the reply from Newer Supplier on RFQ ' || newer || ' %', 'newest first: ' || step;
    DELETE FROM supplier_reply_reviews WHERE gmail_id = 'hr-2';
    -- 086: an advert has a note but asks nothing.
    UPDATE supplier_reply_reviews SET note = 'Advertising their services.', asks = '{}' WHERE gmail_id = 'hr-1';
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step IS DISTINCT FROM wanted, 'advert';
    UPDATE supplier_reply_reviews SET asks = '{other}' WHERE gmail_id = 'hr-1';
    INSERT INTO supplier_quotes (rfq_id, raw_email_id, confidence, review_reasons) VALUES (rfq, 'hr-1', 0, '{price}');
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step IS DISTINCT FROM wanted, 'RFQ with an offer';
END
$$;

ROLLBACK;
\echo 'Hidden supplier reply verified.'
