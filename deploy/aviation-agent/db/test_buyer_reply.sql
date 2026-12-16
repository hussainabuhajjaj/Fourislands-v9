BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    fixture_rfq rfqs%ROWTYPE;
    offer_id bigint;
    rule_id bigint;
    stage deal_status;
    c record;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT * INTO STRICT fixture_rfq FROM rfqs WHERE deal_id = fixture.id;
    INSERT INTO supplier_quotes(rfq_id, raw_email_id, confidence) VALUES (fixture_rfq.id, 'fixture-message-001', 1) RETURNING id INTO offer_id;
    INSERT INTO margin_rules(currency, margin_rate, approved) VALUES ('USD', 0.20, true) RETURNING id INTO rule_id;
    INSERT INTO customer_quotes(deal_id, version, request_key, supplier_quote_id, cost, margin, price, currency, status, margin_rule_id)
    VALUES (fixture.id, 1, 'base', offer_id, 1000.00, 200.00, 1200.00, 'USD', 'sent', rule_id);
    FOREACH stage IN ARRAY ARRAY['sourcing','rfq_sent','quotes_received','quoted']::deal_status[] LOOP
        UPDATE deals SET status = stage WHERE id = fixture.id;
    END LOOP;
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed, received_at) VALUES
        ('br-thanks', 't-br', 'buyer_mail', fixture.id, true, now() - interval '2 hours'),
        ('br-eur', 't-br', 'buyer_mail', fixture.id, true, now() - interval '1 hour'),
        ('br-counter', 't-br', 'buyer_mail', fixture.id, true, now() - interval '3 hours'),
        ('br-supplier', 't-br', 'supplier_mail', fixture.id, true, now() - interval '4 hours');

    -- Nothing is claimed while agents are paused or in shadow mode.
    ASSERT aviation.set_agent_control('shadow', NULL, 'admin:1') = 'shadow';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_buyer_replies(10));
    ASSERT aviation.set_agent_control('draft', NULL, 'admin:1') = 'draft';
    -- Only buyer mail on the quoted deal, one per deal per run, oldest first: the latest is acted on last (049).
    ASSERT (SELECT array_agg(gmail_id) FROM aviation.claim_buyer_replies(10)) = '{br-counter}', 'oldest buyer mail first';
    ASSERT (SELECT array_agg(gmail_id) FROM aviation.claim_buyer_replies(10)) = '{br-thanks}';
    ASSERT (SELECT array_agg(gmail_id) FROM aviation.claim_buyer_replies(10)) = '{br-eur}', 'the latest last';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_buyer_replies(10)), 'each message is claimed once';

    -- A stated offer under cost + 15% gets a counter-offer version for the operator.
    ASSERT aviation.record_buyer_reply('br-counter', '1000', 'usd', NULL) = 'counter';
    ASSERT (SELECT r.actor = 'agent:negotiation' AND r.proposed_price = 1150.00 AND r.quote_id IS NOT NULL
            FROM buyer_reply_reviews b JOIN negotiation_rounds r ON r.id = b.round_id WHERE b.gmail_id = 'br-counter');
    ASSERT aviation.record_buyer_reply('br-counter', '900', 'USD', NULL) IS NULL, 'a review is recorded once';

    ASSERT aviation.record_buyer_reply('br-thanks', NULL, NULL, NULL) = 'no_offer';
    ASSERT aviation.record_buyer_reply('br-eur', '1100', 'EUR', NULL) = 'currency_mismatch';
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'buyer_reply_needs_review' AND input->>'gmail_id' = 'br-eur');
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'buyer_reply_proposed' AND input->>'gmail_id' = 'br-counter');

    -- Garbage from the extractor is refused, not priced.
    INSERT INTO email_messages VALUES ('br-bad', 't-br', 'buyer_mail', fixture.id, true);
    PERFORM aviation.claim_buyer_replies(10);
    ASSERT aviation.record_buyer_reply('br-bad', '1,100.00', 'USD', NULL) = 'failed';
    ASSERT (SELECT note FROM buyer_reply_reviews WHERE gmail_id = 'br-bad') = 'unreadable offer';
END
$$;

ROLLBACK;
\echo 'Buyer reply negotiation verified.'
