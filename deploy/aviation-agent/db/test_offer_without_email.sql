-- 081: without the buyer's email the board names a supplier's open offer instead of "already sourcing".
BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    rfq bigint;
    wanted text;
    step text;
    sourcing constant text := 'You: add the buyer''s email from StockMarket (the agent is already sourcing)';
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT id INTO STRICT rfq FROM rfqs WHERE deal_id = fixture.id;
    UPDATE deals SET status = 'sourcing', condition = 'OH', alternate_conditions = '{AR,SV}' WHERE id = fixture.id;
    UPDATE deals SET status = 'rfq_sent' WHERE id = fixture.id;
    UPDATE contacts SET email = 'owe@email-needed.invalid' WHERE id = fixture.buyer_id;
    DELETE FROM approvals WHERE deal_id = fixture.id;
    DELETE FROM supplier_quotes WHERE rfq_id = rfq;
    UPDATE rfqs SET status = 'sent', sent_at = now() WHERE id = rfq;
    SELECT 'You: add the buyer''s email from StockMarket (' || c.company || ' sent an offer on RFQ ' || rfq || ' in condition NE)'
    INTO STRICT wanted FROM rfqs r JOIN contacts c ON c.id = r.supplier_id WHERE r.id = rfq;

    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step = sourcing, step;

    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed) VALUES ('owe-1', 't-owe', 'supplier_mail', fixture.id, true);
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, raw_email_id, confidence, review_reasons)
    VALUES (rfq, 25875, 'GBP', 'NE', 'owe-1', 1, '{condition_not_accepted}');
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step = wanted, step;

    -- An expired offer or a closed RFQ is no longer an offer.
    UPDATE supplier_quotes SET valid_until = now() - interval '1 day' WHERE raw_email_id = 'owe-1';
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step = sourcing, 'expired: ' || step;
    UPDATE supplier_quotes SET valid_until = NULL WHERE raw_email_id = 'owe-1';
    UPDATE rfqs SET status = 'no_bid' WHERE id = rfq;
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step = sourcing, 'closed RFQ: ' || step;
END
$$;

ROLLBACK;
\echo 'Offer without buyer email verified.'
