-- 070: a buyer quote whose supplier price changed cannot be approved and is priced again.
BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    fixture_rfq rfqs%ROWTYPE;
    stage deal_status;
    claimed record;
    step text;
    rule bigint;
    offer bigint;
    newer bigint;
    v1 bigint;
    v2 bigint;
    v3 bigint;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT * INTO STRICT fixture_rfq FROM rfqs WHERE deal_id = fixture.id;
    UPDATE deals SET condition = 'NE', certs_required = '{}', alternate_conditions = '{}' WHERE id = fixture.id;
    FOREACH stage IN ARRAY ARRAY['sourcing','rfq_sent','quotes_received']::deal_status[] LOOP
        UPDATE deals SET status = stage WHERE id = fixture.id;
    END LOOP;
    UPDATE rfqs SET status = 'quoted', sent_at = now() WHERE id = fixture_rfq.id;
    DELETE FROM supplier_quotes WHERE rfq_id = fixture_rfq.id;
    ASSERT aviation.set_agent_control('draft', NULL, 'admin:1') = 'draft';
    UPDATE margin_rules SET approved = false;
    INSERT INTO margin_rules (currency, margin_rate, approved) VALUES ('USD', 0.3, true) RETURNING id INTO rule;
    INSERT INTO email_messages VALUES ('pc-1', 't-pc', 'supplier_quote', fixture.id, true), ('pc-2', 't-pc', 'supplier_quote', fixture.id, true),
        ('pc-3', 't-pc', 'supplier_quote', fixture.id, true);
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, raw_email_id, confidence)
    VALUES (fixture_rfq.id, 100, 'USD', 'NE', 'pc-1', 1) RETURNING id INTO offer;

    SELECT * INTO STRICT claimed FROM aviation.claim_auto_buyer_quotes(10);
    ASSERT claimed.request_key = 'auto-offer-' || offer, claimed::text;
    INSERT INTO customer_quotes (deal_id, version, request_key, supplier_quote_id, cost, margin, price, currency, margin_rule_id)
    VALUES (fixture.id, 901, claimed.request_key, offer, 200, 60, 260.00, 'USD', rule) RETURNING id INTO v1;
    ASSERT aviation.record_auto_buyer_quote(offer, v1, NULL) = 'drafted';
    ASSERT (SELECT (offer_price, offer_currency) FROM customer_quotes WHERE id = v1) = (100::numeric, 'USD'::text);
    UPDATE supplier_quotes SET auto_quote_claimed_at = now() - interval '1 hour' WHERE id = offer;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_auto_buyer_quotes(10)), 'nothing changed, nothing to price';

    -- An alternative in another condition does not replace the offer.
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, raw_email_id, confidence, review_reasons)
    VALUES (fixture_rfq.id, 80, 'USD', 'OH', 'pc-2', 0, '{condition_not_accepted}');
    ASSERT NOT aviation.offer_price_changed(offer, 100, 'USD');
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step LIKE 'You: approve buyer quote V901%', step;

    -- The supplier corrects the price on the same offer: V901 is refused and a new version is priced under its own key.
    UPDATE supplier_quotes SET price = 120 WHERE id = offer;
    ASSERT aviation.approve_panel_buyer_quote(fixture.id, v1, 'admin:1') IS NULL, 'old cost';
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step LIKE 'You: buyer quote V901 no longer matches%', step;
    SELECT * INTO STRICT claimed FROM aviation.claim_auto_buyer_quotes(10);
    ASSERT (claimed.supplier_quote_id, claimed.request_key) = (offer, 'auto-offer-' || offer || '-v902'), claimed::text;
    INSERT INTO customer_quotes (deal_id, version, request_key, supplier_quote_id, cost, margin, price, currency, margin_rule_id)
    VALUES (fixture.id, 902, claimed.request_key, offer, 240, 72, 312.00, 'USD', rule) RETURNING id INTO v2;
    ASSERT aviation.record_auto_buyer_quote(offer, v2, NULL) = 'drafted', 'recorded again';

    -- A newer email with a higher price: the cheaper old offer is never priced again.
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, raw_email_id, confidence, review_reasons)
    VALUES (fixture_rfq.id, 150, 'USD', NULL, 'pc-3', 0, '{condition}') RETURNING id INTO newer;
    UPDATE supplier_quotes SET auto_quote_claimed_at = now() - interval '1 hour' WHERE id = offer;
    ASSERT aviation.approve_panel_buyer_quote(fixture.id, v2, 'admin:1') IS NULL;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_auto_buyer_quotes(10)), 'waits until the supplier states the condition';
    UPDATE supplier_quotes SET condition = 'NE', review_reasons = '{}', confidence = 1 WHERE id = newer;
    SELECT * INTO STRICT claimed FROM aviation.claim_auto_buyer_quotes(10);
    ASSERT (claimed.supplier_quote_id, claimed.request_key) = (newer, 'auto-offer-' || newer || '-v903'), claimed::text;
    INSERT INTO customer_quotes (deal_id, version, request_key, supplier_quote_id, cost, margin, price, currency, margin_rule_id)
    VALUES (fixture.id, 903, claimed.request_key, newer, 300, 90, 390.00, 'USD', rule) RETURNING id INTO v3;
    PERFORM aviation.record_auto_buyer_quote(newer, v3, NULL);
    ASSERT aviation.approve_panel_buyer_quote(fixture.id, v2, 'admin:1') IS NULL, 'the old version stays refused';
    ASSERT aviation.approve_panel_buyer_quote(fixture.id, v3, 'admin:1') = v3, 'the current one is approved';
    UPDATE supplier_quotes SET price = 160, auto_quote_claimed_at = now() - interval '1 hour' WHERE id = newer;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_auto_buyer_quotes(10)), 'never re-priced once approved';

    -- A negotiated version keeps the supplier price of its base, so a change since then shows.
    UPDATE customer_quotes SET status = 'sent' WHERE id = v3;
    UPDATE deals SET status = 'quoted' WHERE id = fixture.id;
    PERFORM aviation.propose_negotiation(fixture.id, v3, 380, 'admin:1');
    ASSERT (SELECT offer_price FROM customer_quotes WHERE deal_id = fixture.id AND version = 904) = 150;
    ASSERT aviation.approve_panel_buyer_quote(fixture.id, (SELECT id FROM customer_quotes WHERE deal_id = fixture.id AND version = 904), 'admin:1') IS NULL;
END
$$;

ROLLBACK;
\echo 'Changed supplier price verified.'
