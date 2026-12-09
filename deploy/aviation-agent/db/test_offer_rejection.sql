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
    -- The finder may add suppliers to a deal that already has offers; the operator still approves them.
    ASSERT aviation.record_supplier_suggestion(search, 'Found Supplier', 'found@example.test', 'https://example.test/p') IS NOT NULL;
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
END
$$;
ROLLBACK;
\echo Offer rejection and new search verified.
