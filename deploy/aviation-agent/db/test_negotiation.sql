BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture_deal bigint;
    fixture_rfq rfqs%ROWTYPE;
    offer_id bigint;
    rule_id bigint;
    base bigint;
    low bigint;
    r negotiation_rounds%ROWTYPE;
    stage deal_status;
BEGIN
    SELECT id INTO STRICT fixture_deal FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT * INTO STRICT fixture_rfq FROM rfqs WHERE deal_id = fixture_deal;
    INSERT INTO supplier_quotes(rfq_id, raw_email_id, confidence) VALUES (fixture_rfq.id, 'fixture-message-001', 1)
        RETURNING id INTO offer_id;
    INSERT INTO margin_rules(currency, margin_rate, approved) VALUES ('USD', 0.20, true) RETURNING id INTO rule_id;
    INSERT INTO customer_quotes(deal_id, version, request_key, supplier_quote_id, cost, margin, price, currency, status, margin_rule_id)
    VALUES (fixture_deal, 1, 'base', offer_id, 1000.00, 200.00, 1200.00, 'USD', 'sent', rule_id) RETURNING id INTO base;

    ASSERT aviation.propose_negotiation(fixture_deal, base, 1100, 'admin:1') IS NULL, 'deal must be quoted';
    FOREACH stage IN ARRAY ARRAY['sourcing','rfq_sent','quotes_received','quoted']::deal_status[] LOOP
        UPDATE deals SET status = stage WHERE id = fixture_deal;
    END LOOP;
    ASSERT aviation.propose_negotiation(fixture_deal, base, 1100, 'someone') IS NULL, 'only admins or the negotiation agent';
    ASSERT aviation.propose_negotiation(fixture_deal, base, 0, 'admin:1') IS NULL;

    -- Offer at or above the quote: accept the quoted price, no new version.
    r := aviation.propose_negotiation(fixture_deal, base, 1250, 'agent:negotiation');
    ASSERT r.decision = 'accept' AND r.proposed_price = 1200.00 AND r.quote_id IS NULL AND r.floor_price = 1150.00;

    -- Offer inside the band: accept it as a new version for approval.
    r := aviation.propose_negotiation(fixture_deal, base, 1180, 'admin:1');
    ASSERT r.decision = 'accept' AND r.proposed_price = 1180.00;
    ASSERT (SELECT (version, price, margin, status, supplier_quote_id, margin_rule_id, request_key)
            = (2, 1180.00, 180.00, 'draft', offer_id, rule_id, 'negotiation-' || r.id)
            FROM customer_quotes WHERE id = r.quote_id);

    -- Below the band: counter halfway, never under cost + 15%.
    r := aviation.propose_negotiation(fixture_deal, base, 1140, 'admin:1');
    ASSERT r.decision = 'counter' AND r.proposed_price = 1170.00, r.proposed_price::text;
    r := aviation.propose_negotiation(fixture_deal, base, 900.004, 'admin:1');
    ASSERT r.decision = 'counter' AND r.proposed_price = 1150.00 AND r.buyer_offer = 900.01, r.proposed_price::text;
    ASSERT (SELECT scale(price) FROM customer_quotes WHERE id = r.quote_id) = 2, 'keeps the quote precision';

    -- A quote already under the band goes to the operator.
    INSERT INTO customer_quotes(deal_id, version, request_key, supplier_quote_id, cost, margin, price, currency, status, margin_rule_id)
    VALUES (fixture_deal, 10, 'low', offer_id, 1000.00, 100.00, 1100.00, 'USD', 'sent', rule_id) RETURNING id INTO low;
    r := aviation.propose_negotiation(fixture_deal, low, 1050, 'admin:1');
    ASSERT r.decision = 'refer' AND r.proposed_price IS NULL AND r.quote_id IS NULL;

    UPDATE customer_quotes SET status = 'draft' WHERE id = base;
    ASSERT aviation.propose_negotiation(fixture_deal, base, 1100, 'admin:1') IS NULL, 'only a quote the buyer received';
    ASSERT (SELECT count(*) FROM aviation.panel_negotiation_rounds(fixture_deal)) = 5;
    ASSERT (SELECT count(*) FROM audit_log WHERE action = 'negotiation_round' AND deal_id = fixture_deal) = 5;
END
$$;

ROLLBACK;
\echo 'Negotiation verified.'
