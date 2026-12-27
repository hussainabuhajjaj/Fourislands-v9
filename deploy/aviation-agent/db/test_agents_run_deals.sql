-- 071: routine quotes approve themselves up to the limit; an unsourced deal is searched again and then closed.
BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    fixture_rfq rfqs%ROWTYPE;
    stage deal_status;
    rule bigint;
    offer bigint;
    v bigint;
    step text;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT * INTO STRICT fixture_rfq FROM rfqs WHERE deal_id = fixture.id;
    UPDATE deals SET condition = 'NE', certs_required = '{}', alternate_conditions = '{}' WHERE id = fixture.id;
    FOREACH stage IN ARRAY ARRAY['sourcing','rfq_sent','quotes_received']::deal_status[] LOOP
        UPDATE deals SET status = stage WHERE id = fixture.id;
    END LOOP;
    UPDATE rfqs SET status = 'quoted', sent_at = now() - interval '20 days' WHERE id = fixture_rfq.id;
    DELETE FROM supplier_quotes WHERE rfq_id = fixture_rfq.id;
    DELETE FROM approvals WHERE deal_id = fixture.id;
    INSERT INTO margin_rules (currency, margin_rate, approved) VALUES ('USD', 0.3, true) RETURNING id INTO rule;
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed, received_at)
    VALUES ('ar-1', 't-ar', 'supplier_quote', fixture.id, true, now() - interval '20 days');
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, raw_email_id, confidence)
    VALUES (fixture_rfq.id, 100, 'USD', 'NE', 'ar-1', 1) RETURNING id INTO offer;
    INSERT INTO customer_quotes (deal_id, version, request_key, supplier_quote_id, cost, margin, price, currency, margin_rule_id)
    VALUES (fixture.id, 901, 'auto-offer-ar', offer, 200, 60, 260.00, 'USD', rule) RETURNING id INTO v;

    ASSERT aviation.set_agent_limits(1000, NULL, 'agent:auto') IS NULL, 'operators only';
    ASSERT aviation.set_agent_limits(-1, NULL, 'admin:1') IS NULL;
    ASSERT aviation.set_agent_limits(1000, NULL, 'admin:1');
    ASSERT (SELECT (quote_limit, order_limit) FROM aviation.agent_limits()) = ('1000'::text, NULL::text);

    PERFORM aviation.set_agent_control('draft', NULL, 'admin:1');
    ASSERT NOT aviation.routine_buyer_quote(v), 'only in send mode';
    PERFORM aviation.set_agent_control('send', NULL, 'admin:1');
    ASSERT aviation.routine_buyer_quote(v);
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step = 'Agent: issuing buyer quote V901 (USD 260.00)', step;
    PERFORM aviation.set_agent_limits(259.99, NULL, 'admin:1');
    ASSERT NOT aviation.routine_buyer_quote(v), 'over the limit';
    PERFORM aviation.set_agent_limits(NULL, NULL, 'admin:1');
    ASSERT NOT aviation.routine_buyer_quote(v), 'switched off';
    PERFORM aviation.set_agent_limits(260, NULL, 'admin:1');
    UPDATE supplier_quotes SET supplier_note = 'Price is exchange plus core' WHERE id = offer;
    ASSERT NOT aviation.routine_buyer_quote(v), 'an exchange price is not an outright price';
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step LIKE 'You: approve buyer quote V901%', step;
    UPDATE supplier_quotes SET supplier_note = 'Valid as long as stock lasts' WHERE id = offer;
    UPDATE customer_quotes SET price = 229.99 WHERE id = v;
    ASSERT NOT aviation.routine_buyer_quote(v), 'below the 15% floor';
    UPDATE customer_quotes SET price = 260.00 WHERE id = v;
    UPDATE supplier_quotes SET price = 120 WHERE id = offer;
    ASSERT aviation.approve_routine_buyer_quotes() = 0, 'the supplier price changed';
    UPDATE supplier_quotes SET price = 100 WHERE id = offer;
    ASSERT (SELECT (c.quote_id, c.step) FROM aviation.claim_customer_quote_steps(5) c WHERE c.quote_id = v) = (v, 'export'::text);
    ASSERT (SELECT export_approved_by FROM customer_quotes WHERE id = v) = 'agent:auto';

    -- Unsourced: an offer keeps the deal open; without one it closes 14 days after the last activity.
    INSERT INTO supplier_searches (deal_id, requested_by, status, finished_at) VALUES (fixture.id, 'agent:supplier_finder', 'done', now());
    ASSERT aviation.unsourced_close_at(fixture.id) IS NULL, 'there is an offer';
    DELETE FROM customer_quotes WHERE id = v;
    DELETE FROM supplier_quotes WHERE id = offer;
    DELETE FROM deal_supplier_listings WHERE deal_id = fixture.id;
    UPDATE rfqs SET status = 'no_bid' WHERE id = fixture_rfq.id;
    ASSERT aviation.unsourced_close_at(fixture.id) >= timestamptz '2027-01-11 00:00+00', 'never counted from before the rule';
    ASSERT aviation.next_supplier_search(fixture.id, 3) IS NOT NULL;
    UPDATE rfqs SET last_follow_up_at = now() + interval '1 year' WHERE id = fixture_rfq.id;
    ASSERT aviation.unsourced_close_at(fixture.id) = now() + interval '1 year' + interval '14 days', 'counts from the last reminder';
    ASSERT aviation.close_unsourced_deals() = 0;
END
$$;

-- Move the rule's start back to see a deal close.
DO $$
BEGIN
    EXECUTE replace(pg_get_functiondef('aviation.unsourced_close_at(bigint)'::regprocedure), '2026-12-28', '2020-01-01');
    UPDATE rfqs SET last_follow_up_at = NULL;
    UPDATE deals SET created_at = now() - interval '20 days' WHERE source_request_id = 'request-001';
    UPDATE email_messages SET received_at = now() - interval '20 days';
    ASSERT aviation.close_unsourced_deals() = 1;
    ASSERT (SELECT status FROM deals WHERE source_request_id = 'request-001') = 'lost';
END
$$;

ROLLBACK;
\echo 'Agents run deals verified.'
