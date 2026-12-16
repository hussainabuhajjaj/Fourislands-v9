BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    fixture_rfq rfqs%ROWTYPE;
    stage deal_status;
    offer bigint;
    search bigint;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT * INTO STRICT fixture_rfq FROM rfqs WHERE deal_id = fixture.id;
    UPDATE deals SET condition = 'NE' WHERE id = fixture.id;
    FOREACH stage IN ARRAY ARRAY['sourcing','rfq_sent','quotes_received']::deal_status[] LOOP
        UPDATE deals SET status = stage WHERE id = fixture.id;
    END LOOP;
    UPDATE rfqs SET status = 'quoted', sent_at = now() - interval '4 days' WHERE id = fixture_rfq.id;
    ASSERT aviation.set_agent_control('draft', NULL, 'admin:1') = 'draft';
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed) VALUES
        ('rj-1', 't-rj', 'supplier_quote', fixture.id, true), ('rj-2', 't-rj', 'supplier_quote', fixture.id, true),
        ('rj-3', 't-rj', 'supplier_quote', fixture.id, true);
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, valid_until, raw_email_id, confidence)
    VALUES (fixture_rfq.id, 1000, 'USD', 'NE', now() + interval '30 days', 'rj-1', 1) RETURNING id INTO offer;

    -- Without a buyer target, or with an offer the target allows, the agent waits.
    PERFORM aviation.claim_supplier_searches(2, 3);
    UPDATE deals SET buyer_target_unit_price = 1200, buyer_target_currency = 'USD' WHERE id = fixture.id;
    PERFORM aviation.claim_supplier_searches(2, 3);
    UPDATE deals SET buyer_target_unit_price = 1100, buyer_target_currency = 'EUR' WHERE id = fixture.id;
    PERFORM aviation.claim_supplier_searches(2, 3);
    ASSERT NOT EXISTS (SELECT FROM supplier_searches WHERE deal_id = fixture.id), 'no search yet';
    ASSERT (SELECT review_reasons FROM supplier_quotes WHERE id = offer) = '{}', 'nothing rejected yet';

    -- 1000 is above 1100 / 1.15 = 956.52: the offer is rejected and a search starts in the same run.
    UPDATE deals SET buyer_target_currency = 'USD' WHERE id = fixture.id;
    SELECT search_id INTO STRICT search FROM aviation.claim_supplier_searches(2, 3) WHERE deal_id = fixture.id;
    ASSERT (SELECT review_reasons FROM supplier_quotes WHERE id = offer) = '{over_buyer_target}';
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'supplier_offer_rejected' AND (input->>'quote_id')::bigint = offer
        AND output->>'reason' = 'over_buyer_target');
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_auto_buyer_quotes(10)), 'a rejected offer is never priced';
    -- The finder may add suppliers to a deal that already has offers, and approves them itself (052).
    ASSERT aviation.record_supplier_suggestion(search, 'Found Supplier', 'found@example.test', 'https://example.test/p') IS NOT NULL;
    ASSERT EXISTS (SELECT FROM rfqs r JOIN contacts c ON c.id = r.supplier_id
                   WHERE r.deal_id = fixture.id AND c.email = 'found@example.test'), 'the agent approved it';
    -- From here the listing stands for one still waiting on the operator, as on a deal not yet reviewed.
    DELETE FROM rfqs r USING contacts c WHERE c.id = r.supplier_id AND r.deal_id = fixture.id AND c.email = 'found@example.test';
    ASSERT aviation.finish_supplier_search(search, NULL) = 'done';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_searches(2, 3)), 'no new offer, no new search';

    -- A new offer over the target: rejected, second search. A third: rejected, but 2 agent searches is the limit.
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, valid_until, raw_email_id, confidence)
    VALUES (fixture_rfq.id, 990, 'USD', 'NE', now() + interval '30 days', 'rj-2', 1);
    SELECT search_id INTO STRICT search FROM aviation.claim_supplier_searches(2, 3);
    ASSERT aviation.finish_supplier_search(search, 'nothing found') = 'retry', 'small model first (048)';
    ASSERT (SELECT search_id FROM aviation.claim_supplier_searches(2, 3)) = search;
    ASSERT aviation.finish_supplier_search(search, 'nothing found') = 'failed';
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, valid_until, raw_email_id, confidence)
    VALUES (fixture_rfq.id, 980, 'USD', 'NE', now() + interval '30 days', 'rj-3', 1);
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_searches(2, 3)), 'at most 2 agent searches';
    ASSERT (SELECT count(*) FROM supplier_quotes q WHERE q.rfq_id = fixture_rfq.id
        AND q.review_reasons = '{over_buyer_target}') = 3, 'every offer over the target is rejected';

    -- 050: both searches over, but a supplier the agent found still waits on the operator: nothing changes yet.
    PERFORM aviation.claim_supplier_searches(2, 3);
    ASSERT (SELECT target_waived_at IS NULL FROM deals WHERE id = fixture.id);
    ASSERT (SELECT next_step FROM aviation.panel_agent_board() WHERE id = fixture.id)
        = 'You: approve or remove the suppliers the agent found';
    -- The operator removes it: the agent waives the target and the cheapest offer is quoted to the buyer.
    DELETE FROM deal_supplier_listings WHERE deal_id = fixture.id AND found_by IS NOT NULL;
    PERFORM aviation.claim_supplier_searches(2, 3);
    ASSERT (SELECT target_waived_at IS NOT NULL FROM deals WHERE id = fixture.id);
    ASSERT NOT EXISTS (SELECT FROM supplier_quotes q WHERE q.rfq_id = fixture_rfq.id AND q.review_reasons <> '{}'),
        'offers released';
    ASSERT EXISTS (SELECT FROM audit_log WHERE deal_id = fixture.id AND action = 'buyer_target_waived'
        AND (output->>'offers_released')::int = 3);
    PERFORM aviation.claim_supplier_searches(2, 3);
    ASSERT NOT EXISTS (SELECT FROM supplier_quotes q WHERE q.rfq_id = fixture_rfq.id AND q.review_reasons <> '{}'),
        'not rejected again once waived';
    INSERT INTO margin_rules (currency, margin_rate, approved) VALUES ('USD', 0.15, true);
    ASSERT (SELECT price FROM supplier_quotes WHERE id = (SELECT supplier_quote_id FROM aviation.claim_auto_buyer_quotes(10)
        WHERE deal_id = fixture.id)) = 980, 'the cheapest offer is priced, above the target';
    ASSERT (SELECT next_step FROM aviation.panel_agent_board() WHERE id = fixture.id) LIKE 'Agent: no offer meets%';

    -- Quoted at our best price: buyer mail keeps the deal open; 7 quiet days close it as lost.
    INSERT INTO customer_quotes (deal_id, version, cost, margin, price, currency, status)
    VALUES (fixture.id, 1, 980, 147, 1127, 'USD', 'sent');
    UPDATE deals SET status = 'quoted' WHERE id = fixture.id;
    UPDATE audit_log SET occurred_at = now() - interval '8 days'
    WHERE deal_id = fixture.id AND action = 'deal_status_changed' AND output->>'to' = 'quoted';
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed, received_at)
    VALUES ('rj-buyer', 't-rj-buyer', 'buyer_mail', fixture.id, true, now() - interval '2 days');
    PERFORM aviation.claim_supplier_searches(2, 3);
    ASSERT (SELECT status FROM deals WHERE id = fixture.id) = 'quoted', 'the buyer answered';
    UPDATE email_messages SET received_at = now() - interval '9 days' WHERE gmail_id = 'rj-buyer';
    PERFORM aviation.claim_supplier_searches(2, 3);
    ASSERT (SELECT status FROM deals WHERE id = fixture.id) = 'lost';
    ASSERT EXISTS (SELECT FROM audit_log WHERE deal_id = fixture.id AND action = 'deal_closed_lost'
        AND output->>'reason' LIKE 'no buyer reply%');

    -- The operator closes a deal as lost; agents and closed deals are refused.
    ASSERT aviation.close_deal_lost(fixture.id, 'x', 'admin:1') IS NULL, 'already lost';
    INSERT INTO deals (buyer_id, part_id, qty, source, source_request_id, status)
    VALUES (fixture.buyer_id, fixture.part_id, 1, 'fixture', 'close-me', 'new') RETURNING id INTO offer;
    ASSERT aviation.close_deal_lost(offer, 'buyer said no', 'agent:x') IS NULL, 'agents cannot';
    ASSERT aviation.close_deal_lost(offer, ' buyer said no ', 'admin:1') = offer;
    ASSERT (SELECT status FROM deals WHERE id = offer) = 'lost';
    ASSERT EXISTS (SELECT FROM audit_log WHERE deal_id = offer AND actor = 'admin:1' AND output->>'reason' = 'buyer said no');
END
$$;
ROLLBACK;
\echo Offer rejection and new search verified.
