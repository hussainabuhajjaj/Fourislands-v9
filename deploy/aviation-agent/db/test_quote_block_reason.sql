-- 074: the panel says exactly why a quote is blocked, and the operator can record the buyer's acceptance after offers arrive.
BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    rfq bigint;
    offer bigint;
    rule bigint;
    quote bigint;
    stage deal_status;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT id INTO STRICT rfq FROM rfqs WHERE deal_id = fixture.id;
    UPDATE deals SET condition = 'AR', certs_required = '{}', alternate_conditions = '{}' WHERE id = fixture.id;
    FOREACH stage IN ARRAY ARRAY['sourcing','rfq_sent','quotes_received']::deal_status[] LOOP
        UPDATE deals SET status = stage WHERE id = fixture.id;
    END LOOP;
    DELETE FROM supplier_quotes WHERE rfq_id = rfq;
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed) VALUES ('qb-1', 't-qb', 'supplier_quote', fixture.id, true);
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, raw_email_id, confidence, review_reasons)
    VALUES (rfq, 12100, 'USD', 'OH', 'qb-1', 0, '{condition_not_accepted}') RETURNING id INTO offer;
    INSERT INTO margin_rules (currency, margin_rate, approved) VALUES ('USD', 0.30, true) RETURNING id INTO rule;
    INSERT INTO customer_quotes (deal_id, version, request_key, supplier_quote_id, margin_rule_id, cost, margin, price, currency, status, offer_price, offer_currency)
    VALUES (fixture.id, 950, 'qb', offer, rule, 12100, 3630, 15730.00, 'USD', 'draft', 12100, 'USD') RETURNING id INTO quote;

    ASSERT aviation.panel_quote_block(quote) LIKE 'The supplier offers condition OH, but the buyer asked for AR and has not accepted OH.%', aviation.panel_quote_block(quote);
    ASSERT aviation.approve_panel_buyer_quote(fixture.id, quote, 'admin:1') IS NULL;

    -- The operator records that the buyer accepts OH: the offer is released and the quote can be approved.
    ASSERT aviation.set_panel_deal_terms(fixture.id, '{OH}', false, 'admin:1') = fixture.id, 'also once offers arrived';
    ASSERT (SELECT review_reasons FROM supplier_quotes WHERE id = offer) = '{}';
    ASSERT aviation.panel_quote_block(quote) IS NULL, aviation.panel_quote_block(quote);

    -- Taking it back blocks the quote again.
    ASSERT aviation.set_panel_deal_terms(fixture.id, '{}', false, 'admin:1') = fixture.id;
    ASSERT aviation.panel_quote_block(quote) LIKE '%has not accepted OH%';
    ASSERT aviation.approve_panel_buyer_quote(fixture.id, quote, 'admin:1') IS NULL;
    ASSERT aviation.set_panel_deal_terms(fixture.id, '{OH}', false, 'admin:1') = fixture.id;

    -- Every other reason, and approval refuses each of them.
    UPDATE supplier_quotes SET price = 13000 WHERE id = offer;
    ASSERT aviation.panel_quote_block(quote) LIKE 'The supplier changed its price.%';
    UPDATE supplier_quotes SET price = 12100, valid_until = now() - interval '1 day' WHERE id = offer;
    ASSERT aviation.panel_quote_block(quote) LIKE 'The supplier offer expired on %';
    UPDATE supplier_quotes SET valid_until = NULL, moq = fixture.qty + 1 WHERE id = offer;
    ASSERT aviation.panel_quote_block(quote) LIKE 'The supplier sells at least%';
    UPDATE supplier_quotes SET moq = NULL, confidence = 0.5 WHERE id = offer;
    ASSERT aviation.panel_quote_block(quote) LIKE 'The supplier offer still needs a check%';
    UPDATE supplier_quotes SET confidence = 1 WHERE id = offer;
    UPDATE deals SET certs_required = '{8130-3}' WHERE id = fixture.id;
    ASSERT aviation.panel_quote_block(quote) LIKE '%every certificate the buyer requires (8130-3).';
    UPDATE deals SET certs_required = '{}' WHERE id = fixture.id;
    UPDATE margin_rules SET approved = false WHERE id = rule;
    ASSERT aviation.panel_quote_block(quote) IS NOT NULL;
    ASSERT aviation.approve_panel_buyer_quote(fixture.id, quote, 'admin:1') IS NULL;
    UPDATE margin_rules SET approved = true WHERE id = rule;
    ASSERT aviation.panel_quote_block(quote) IS NULL;
    ASSERT aviation.approve_panel_buyer_quote(fixture.id, quote, 'admin:1') = quote, 'no reason means it can be approved';
END
$$;

ROLLBACK;
\echo 'Quote block reasons verified.'
