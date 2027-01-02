-- 068: the agent asks the buyer about the condition suppliers offer (deal 28), and acts on the answer.
BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    fixture_rfq rfqs%ROWTYPE;
    stage deal_status;
    asked record;
    step text;
    offer bigint;
    rule bigint;
    quote bigint;
    reply jsonb := '{"aircraft":null,"target_price":null,"currency":null,"price_basis":null}';
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT * INTO STRICT fixture_rfq FROM rfqs WHERE deal_id = fixture.id;
    UPDATE deals SET condition = 'NE', certs_required = '{}', alternate_conditions = '{}', gmail_thread_id = NULL WHERE id = fixture.id;
    FOREACH stage IN ARRAY ARRAY['sourcing','rfq_sent']::deal_status[] LOOP
        UPDATE deals SET status = stage WHERE id = fixture.id;
    END LOOP;
    UPDATE rfqs SET status = 'sent', sent_at = now() - interval '4 days' WHERE id = fixture_rfq.id;
    DELETE FROM supplier_quotes WHERE rfq_id = fixture_rfq.id;
    ASSERT aviation.set_agent_control('draft', NULL, 'admin:1') = 'draft';
    ASSERT aviation.set_agent_send_policy('{supplier_follow_up,buyer_condition_question}', '{}', 'admin:1');

    INSERT INTO email_messages VALUES ('cond-offer', 't-cond-offer', 'supplier_mail', fixture.id, true);
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, raw_email_id, confidence, review_reasons)
    VALUES (fixture_rfq.id, 14000, 'USD', 'OH', 'cond-offer', 0, '{condition_not_accepted,price_basis}') RETURNING id INTO offer;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_buyer_condition_questions(10)), 'the supplier still has to clarify the offer';
    UPDATE supplier_quotes SET review_reasons = '{condition_not_accepted}' WHERE id = offer;
    ASSERT aviation.set_agent_control('shadow', NULL, 'admin:1') = 'shadow';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_buyer_condition_questions(10)), 'not in shadow mode';
    ASSERT aviation.set_agent_control('draft', NULL, 'admin:1') = 'draft';

    -- The question: to the buyer, without the supplier or any price.
    SELECT * INTO STRICT asked FROM aviation.claim_buyer_condition_questions(10);
    ASSERT asked.recipient = (SELECT email FROM contacts WHERE id = fixture.buyer_id), asked::text;
    ASSERT asked.body LIKE '%part number FIXTURE-001 (quantity ' || fixture.qty || ', condition NE).%in this condition: overhauled (OH).%acceptable?%', asked.body;
    ASSERT asked.body NOT LIKE '%14000%' AND asked.body NOT LIKE '%USD%'
        AND position((SELECT c.company FROM contacts c WHERE c.id = fixture_rfq.supplier_id) IN asked.body) = 0, asked.body;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_buyer_condition_questions(10)), 'claimed once';
    ASSERT aviation.record_buyer_condition_question(asked.question_id, NULL, 't-ask') IS NULL, 'no draft, nothing recorded';
    UPDATE buyer_condition_questions SET claimed_at = now() - interval '20 minutes' WHERE id = asked.question_id;
    SELECT * INTO STRICT asked FROM aviation.claim_buyer_condition_questions(10);
    ASSERT aviation.record_buyer_condition_question(asked.question_id, 'cond-draft-1', 't-ask') IS NOT NULL, 'a failed run is retried';
    ASSERT (SELECT (message_type, status) FROM approvals WHERE gmail_draft_id = 'cond-draft-1') = ('buyer_condition_question'::text, 'approved'::text);
    ASSERT (SELECT gmail_thread_id FROM deals WHERE id = fixture.id) = 't-ask', 'the answer is linked by its thread';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_buyer_condition_questions(10)), 'asked once';
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step LIKE 'Buyer: answer whether condition OH is acceptable%', step;

    -- Silent for 3 days after sending: one reminder.
    UPDATE approvals SET sent_at = now() - interval '4 days' WHERE gmail_draft_id = 'cond-draft-1';
    UPDATE buyer_condition_questions SET asked_at = now() - interval '4 days' WHERE id = asked.question_id;
    SELECT * INTO STRICT asked FROM aviation.claim_buyer_condition_questions(10);
    ASSERT asked.body LIKE '%following up on our question%', asked.body;
    ASSERT aviation.record_buyer_condition_question(asked.question_id, 'cond-draft-2', 't-other') IS NOT NULL;
    UPDATE approvals SET sent_at = now() - interval '4 days' WHERE gmail_draft_id = 'cond-draft-2';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_buyer_condition_questions(10)), 'one reminder only';

    -- An unclear answer goes to the operator and leaves the question open.
    INSERT INTO email_messages VALUES ('cond-1', 't-ask', 'buyer_mail', fixture.id, true);
    WHILE EXISTS (SELECT FROM aviation.claim_buyer_context(10)) LOOP END LOOP;
    PERFORM aviation.record_buyer_context('cond-1', reply, NULL);
    ASSERT (SELECT action FROM audit_log WHERE deal_id = fixture.id ORDER BY id DESC LIMIT 1) = 'buyer_reply_needs_review';

    -- No: the condition stays refused and the finder may look for others.
    BEGIN
        INSERT INTO email_messages VALUES ('cond-no', 't-ask', 'buyer_mail', fixture.id, true);
        PERFORM aviation.claim_buyer_context(10);
        ASSERT aviation.next_supplier_search(fixture.id, 3) IS NULL, 'an open offer stops the search';
        PERFORM aviation.record_buyer_context('cond-no', reply || '{"condition_answer":"no","conditions":[]}', NULL);
        ASSERT (SELECT (status::text, alternate_conditions) FROM deals WHERE id = fixture.id) = ('rfq_sent'::text, '{}'::text[]);
        ASSERT aviation.next_supplier_search(fixture.id, 3) IS NOT NULL, 'a refused offer does not';
        SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
        ASSERT step LIKE 'Agent: the buyer accepts NE only; searching for others on%', step;
        -- 076: another supplier still has to complete an offer in a condition the buyer was not asked about.
        INSERT INTO email_messages VALUES ('cond-open', 't-cond-open', 'supplier_mail', fixture.id, true);
        INSERT INTO supplier_quotes (rfq_id, price, currency, condition, raw_email_id, confidence, review_reasons)
        VALUES (fixture_rfq.id, 29000, 'USD', 'SV', 'cond-open', 0, '{condition_not_accepted,certificates}') RETURNING id INTO quote;
        INSERT INTO supplier_reply_reviews (gmail_id, deal_id, rfq_id, quote_id, outcome, follow_up_draft_id)
        VALUES ('cond-open', fixture.id, fixture_rfq.id, quote, 'quote_needs_review', 'cond-follow');
        INSERT INTO approvals (deal_id, message_type, gmail_draft_id) VALUES (fixture.id, 'supplier_follow_up', 'cond-follow');
        SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
        ASSERT step LIKE 'You: the buyer accepts NE only%', 'the follow-up has not left: ' || step;
        UPDATE approvals SET sent_at = now() WHERE gmail_draft_id = 'cond-follow';
        SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
        ASSERT step LIKE 'Agent: the buyer refused OH; waiting for the supplier to complete the SV offer on RFQ ' || fixture_rfq.id || '%', step;
        -- 077: so does an incomplete offer in the requested condition, or in none.
        UPDATE supplier_quotes SET condition = 'NE', review_reasons = '{price_basis,certificates}' WHERE id = quote;
        SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
        ASSERT step LIKE 'Agent: the buyer refused OH; waiting for the supplier to complete the NE offer on RFQ ' || fixture_rfq.id || '%', step;
        UPDATE supplier_quotes SET condition = NULL WHERE id = quote;
        SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
        ASSERT step LIKE 'Agent: the buyer refused OH; waiting for the supplier to complete the offer on RFQ ' || fixture_rfq.id || '%', step;
        UPDATE approvals SET sent_at = now() - interval '4 days' WHERE gmail_draft_id = 'cond-follow';
        SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
        ASSERT step LIKE 'You: the buyer accepts NE only%', 'a silent supplier goes back to the operator: ' || step;
        RAISE EXCEPTION USING ERRCODE = 'P0099';
    EXCEPTION WHEN SQLSTATE 'P0099' THEN NULL;  -- undo the "no"
    END;

    -- A plain yes accepts what we asked; the offer can then be priced in its own condition.
    INSERT INTO email_messages VALUES ('cond-yes', 't-ask', 'buyer_mail', fixture.id, true);
    ASSERT (SELECT c.asked_conditions FROM aviation.claim_buyer_context(10) c WHERE c.gmail_id = 'cond-yes') = 'OH';
    PERFORM aviation.record_buyer_context('cond-yes', reply || '{"condition_answer":"yes","conditions":[]}', NULL);
    ASSERT (SELECT (status::text, alternate_conditions) FROM deals WHERE id = fixture.id) = ('quotes_received'::text, '{OH}'::text[]);
    ASSERT (SELECT (review_reasons, confidence) FROM supplier_quotes WHERE id = offer) = ('{}'::text[], 1::numeric);
    ASSERT (SELECT status FROM rfqs WHERE id = fixture_rfq.id) = 'quoted';
    ASSERT aviation.quote_margin_input(fixture.id, offer, 'USD', 2)->>'condition' = 'OH';
    UPDATE supplier_quotes SET condition = 'SV' WHERE id = offer;
    ASSERT aviation.quote_margin_input(fixture.id, offer, 'USD', 2) IS NULL, 'a condition the buyer did not accept is never priced';

    -- 069: the supplier corrects the condition after the buyer quote was drafted (deal 16).
    UPDATE supplier_quotes SET condition = 'NE' WHERE id = offer;
    INSERT INTO margin_rules (currency, margin_rate, approved) VALUES ('USD', 0.3, true) RETURNING id INTO rule;
    INSERT INTO customer_quotes (deal_id, version, request_key, supplier_quote_id, cost, margin, price, currency, margin_rule_id)
    SELECT fixture.id, coalesce(max(version), 0) + 1, 'cond-quote', offer, 28000, 8400, 36400, 'USD', rule
    FROM customer_quotes WHERE deal_id = fixture.id RETURNING id INTO quote;
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step LIKE 'You: approve buyer quote V%', step;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_buyer_condition_questions(10)), 'nothing to ask while the offer fits';
    UPDATE supplier_quotes SET condition = 'SV', review_reasons = '{condition_not_accepted}', confidence = 0 WHERE id = offer;
    ASSERT aviation.approve_panel_buyer_quote(fixture.id, quote, 'admin:1') IS NULL;
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step LIKE 'You: buyer quote V% no longer matches its supplier offer%', step;
    SELECT * INTO STRICT asked FROM aviation.claim_buyer_condition_questions(10);
    ASSERT asked.body LIKE '%in this condition: serviceable (SV).%', asked.body;
    ASSERT aviation.record_buyer_condition_question(asked.question_id, 'cond-draft-3', 't-ask') IS NOT NULL;
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step LIKE 'Buyer: answer whether condition SV is acceptable%', step;
    INSERT INTO email_messages VALUES ('cond-yes-2', 't-ask', 'buyer_mail', fixture.id, true);
    PERFORM aviation.claim_buyer_context(10);
    BEGIN
        PERFORM aviation.record_buyer_context('cond-yes-2', reply || '{"condition_answer":"no","conditions":[]}', NULL);
        ASSERT aviation.next_supplier_search(fixture.id, 3) IS NOT NULL, 'refused after a quote draft: search again';
        RAISE EXCEPTION USING ERRCODE = 'P0099';
    EXCEPTION WHEN SQLSTATE 'P0099' THEN NULL;
    END;
    PERFORM aviation.record_buyer_context('cond-yes-2', reply || '{"condition_answer":"yes","conditions":["SV"]}', NULL);
    ASSERT aviation.approve_panel_buyer_quote(fixture.id, quote, 'admin:1') = quote, 'accepted: the same quote can be approved';
END
$$;

ROLLBACK;
\echo 'Buyer condition question verified.'
