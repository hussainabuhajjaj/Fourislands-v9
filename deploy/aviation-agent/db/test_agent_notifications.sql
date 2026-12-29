-- 079: the operator is emailed what is new, once, and a failed email loses nothing.
BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    rfq bigint;
    offer bigint;
    news record;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT id INTO STRICT rfq FROM rfqs WHERE deal_id = fixture.id LIMIT 1;
    UPDATE deals SET created_at = now() - interval '1 day';
    UPDATE audit_log SET occurred_at = now() - interval '1 day';
    UPDATE agent_notifications SET notified_until = now() - interval '1 hour';
    UPDATE agent_controls SET mode = 'send', reviewer_email = 'operator@example.test' WHERE id = 1;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_agent_notifications()), 'no news, no email';
    ASSERT (SELECT notified_until = now() - interval '1 minute' AND claimed_at IS NULL FROM agent_notifications), 'the quiet hour is done';

    UPDATE agent_notifications SET notified_until = now() - interval '1 hour';
    UPDATE deals SET created_at = now() - interval '30 minutes' WHERE id = fixture.id;
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed) VALUES ('news-1', 't-news', 'supplier_quote', fixture.id, true);
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, raw_email_id, confidence, review_reasons)
    VALUES (rfq, 12100, 'USD', 'AR', 'news-1', 0, '{certificates}') RETURNING id INTO offer;
    INSERT INTO audit_log (deal_id, actor, action, input, output, occurred_at) VALUES
        (fixture.id, 'agent:mailbox', 'mail_linked', '{}', '{"kind":"supplier"}', now() - interval '20 minutes'),
        (fixture.id, 'agent:supplier-replies', 'supplier_reply_needs_review', '{"sender":"sales@news.test"}',
            jsonb_build_object('quote_id', offer, 'review_reasons', '["certificates"]'::jsonb), now() - interval '19 minutes'),
        (fixture.id, 'agent:supplier_finder', 'supplier_search_done', '{}', '{"found":2,"note":"two pages checked"}', now() - interval '18 minutes'),
        (fixture.id, 'agent:buyer-context', 'buyer_condition_answered', '{}', '{"asked":["OH"],"answer":"no"}', now() - interval '17 minutes'),
        (fixture.id, 'agent:sender', 'message_sent', NULL, '{"message_type":"supplier_rfq"}', now() - interval '16 minutes'),
        (fixture.id, 'admin:1', 'deal_closed_lost', NULL, '{"reason":"mine"}', now() - interval '15 minutes'),
        (fixture.id, 'agent:mailbox', 'mail_linked', '{}', '{"kind":"buyer"}', now() - interval '10 seconds');

    UPDATE agent_controls SET mode = 'paused' WHERE id = 1;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_agent_notifications()), 'nothing while paused';
    UPDATE agent_controls SET mode = 'send' WHERE id = 1;
    SELECT * INTO STRICT news FROM aviation.claim_agent_notifications();
    ASSERT news.recipient = 'operator@example.test' AND news.total = 6, 'not my own action, nor the last minute: ' || news::text;
    ASSERT (SELECT array_agg(i->>'label' ORDER BY n) FROM jsonb_array_elements(news.items) WITH ORDINALITY x(i, n)) = ARRAY['New deal',
        'New email from the supplier', 'Supplier reply needs a check', 'Supplier search finished', 'Buyer answered our condition question',
        'Email sent'], news.items::text;
    ASSERT news.items->2->>'detail' LIKE '%: USD 12100% AR · certificates', news.items->2->>'detail';
    ASSERT news.items->3->>'detail' = '2 found · two pages checked' AND news.items->4->>'detail' = 'no to OH' AND news.items->5->>'detail' = 'supplier rfq';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_agent_notifications()), 'claimed once';

    -- Gmail is down: the same news comes again later, and only until it was sent.
    ASSERT aviation.record_agent_notification(NULL, 'Gmail needs to be reconnected');
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_agent_notifications()), 'not at once';
    UPDATE agent_notifications SET claimed_at = now() - interval '11 minutes';
    ASSERT (SELECT total FROM aviation.claim_agent_notifications()) = 6, 'nothing is lost';
    ASSERT aviation.record_agent_notification('gmail-1', NULL);
    ASSERT (SELECT notified_until = now() - interval '1 minute' AND failure IS NULL FROM agent_notifications);
    ASSERT aviation.record_agent_notification('gmail-2', NULL) IS NULL, 'recorded once';
    ASSERT (SELECT count(*) FROM aviation.agent_news(now() - interval '1 minute', now())) = 1, 'the last minute is next';
END
$$;

ROLLBACK;
\echo 'Agent notifications verified.'
