-- 077: replies held for review count as answers, and the panel says who wrote, why a message is flagged and what was refused.
BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    rfq bigint;
    offer bigint;
    rule bigint;
    quote bigint;
    before jsonb;
    after jsonb;
    step text;
    stage deal_status;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT id INTO STRICT rfq FROM rfqs WHERE deal_id = fixture.id;
    UPDATE deals SET condition = 'AR', certs_required = '{}', alternate_conditions = '{}' WHERE id = fixture.id;
    UPDATE deals SET status = 'sourcing' WHERE id = fixture.id;
    UPDATE deals SET status = 'rfq_sent' WHERE id = fixture.id;
    DELETE FROM supplier_quotes WHERE rfq_id = rfq;
    UPDATE rfqs SET status = 'sent', sent_at = now() - interval '4 days' WHERE id = rfq;
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed)
    VALUES ('rr-1', 't-rr', 'supplier_mail', fixture.id, true), ('rr-2', 't-rr', 'supplier_mail', fixture.id, true);
    before := aviation.agent_report('week')->'suppliers';

    -- A question leaves the RFQ 'sent', but the supplier did answer.
    INSERT INTO supplier_reply_reviews (gmail_id, deal_id, rfq_id, outcome) VALUES ('rr-1', fixture.id, rfq, 'needs_review');
    after := aviation.agent_report('week')->'suppliers';
    ASSERT (after->>'rfqs_answered')::int = (before->>'rfqs_answered')::int + 1, after::text;
    ASSERT (after->>'no_reply_3_days')::int = (before->>'no_reply_3_days')::int - 1, after::text;
    -- So does an offer recorded without the reader.
    DELETE FROM supplier_reply_reviews WHERE gmail_id = 'rr-1';
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, raw_email_id, confidence, review_reasons)
    VALUES (rfq, 12100, 'USD', 'OH', 'rr-2', 0, '{condition_not_accepted}') RETURNING id INTO offer;
    ASSERT aviation.agent_report('week')->'suppliers'->>'rfqs_answered' = after->>'rfqs_answered';

    -- The timeline names the sender and the reason; the report falls back to the flags.
    INSERT INTO audit_log (deal_id, actor, action, input, output, occurred_at)
    VALUES (fixture.id, 'agent:supplier-replies', 'supplier_reply_needs_review', '{"gmail_id":"rr-2","sender":"sales@rr.test"}',
        '{"outcome":"quote_needs_review","note":null,"review_reasons":["price_basis","certificates"]}', now() - interval '1 second');
    ASSERT EXISTS (SELECT FROM aviation.panel_deal_timeline(fixture.id, NULL, 0) t
        WHERE t.reference = 'agent:supplier-replies · sales@rr.test · price basis, certificates');
    ASSERT EXISTS (SELECT FROM jsonb_array_elements(aviation.agent_report('day')->'agents'->'problems') p
        WHERE p->>'action' = 'supplier_reply_needs_review' AND p->>'note' = 'price basis, certificates');
    ASSERT aviation.review_note('{"note":"see the email","review_reasons":["currency"]}') = 'see the email';
    ASSERT aviation.review_note('{}') IS NULL AND aviation.review_note(NULL) IS NULL;

    -- A refused condition is not offered for ticking; an unanswered question still is.
    UPDATE deals SET status = 'quotes_received' WHERE id = fixture.id;
    INSERT INTO margin_rules (currency, margin_rate, approved) VALUES ('USD', 0.30, true) RETURNING id INTO rule;
    INSERT INTO customer_quotes (deal_id, version, request_key, supplier_quote_id, margin_rule_id, cost, margin, price, currency, status, offer_price, offer_currency)
    VALUES (fixture.id, 977, 'rr', offer, rule, 12100, 3630, 15730.00, 'USD', 'draft', 12100, 'USD') RETURNING id INTO quote;
    INSERT INTO buyer_condition_questions (deal_id, conditions, reminder, gmail_draft_id, asked_at) VALUES (fixture.id, '{OH}', false, 'rr-q', now());
    ASSERT aviation.panel_quote_block(quote) LIKE '%has not accepted OH%';
    UPDATE buyer_condition_questions SET answer = 'no', answered_at = now() WHERE gmail_draft_id = 'rr-q';
    ASSERT aviation.panel_quote_block(quote) = 'The buyer asked for AR and refused condition OH, so this version cannot be used.', aviation.panel_quote_block(quote);

    -- Without the buyer's email, an empty search is reported as one.
    INSERT INTO deals (buyer_id, part_id, qty, condition, status, source, source_request_id)
    SELECT c.id, fixture.part_id, 1, 'NE', 'new', 'fixture', 'rr-email' FROM (
        SELECT id FROM contacts WHERE email LIKE '%@email-needed.invalid' LIMIT 1) c;
    IF NOT FOUND THEN
        INSERT INTO contacts (company, email, type) VALUES ('RR Buyer', 'rr@email-needed.invalid', 'buyer') RETURNING id INTO rule;
        INSERT INTO deals (buyer_id, part_id, qty, condition, status, source, source_request_id)
        VALUES (rule, fixture.part_id, 1, 'NE', 'new', 'fixture', 'rr-email');
    END IF;
    SELECT * INTO STRICT fixture FROM deals WHERE source_request_id = 'rr-email';
    UPDATE deals SET status = 'sourcing' WHERE id = fixture.id;
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step = 'You: add the buyer''s email from StockMarket (the agent is already sourcing)', step;
    INSERT INTO supplier_searches (deal_id, requested_by, status, finished_at) VALUES (fixture.id, 'agent:supplier_finder', 'done', now());
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step = 'You: add the buyer''s email from StockMarket (the agent found no supplier; searching again on '
        || to_char(now() + interval '3 days', 'FMDD Mon') || ')', step;
END
$$;

ROLLBACK;
\echo 'Reply reporting verified.'
