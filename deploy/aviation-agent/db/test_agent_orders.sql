-- 072: a matching buyer PO is recorded and invoiced, then the supplier is ordered from within the limit; silent buyers are reminded.
BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    fixture_rfq rfqs%ROWTYPE;
    stage deal_status;
    good jsonb;
    bad jsonb;
    part text;
    quote bigint;
    offer bigint;
    po bigint;
    spo bigint;
    n integer := 0;
    queued bigint;
    step text;
    claimed record;
    reminder record;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT * INTO STRICT fixture_rfq FROM rfqs WHERE deal_id = fixture.id;
    SELECT p.part_number INTO STRICT part FROM parts p WHERE p.id = fixture.part_id;
    UPDATE deals SET condition = 'NE', certs_required = '{}' WHERE id = fixture.id;
    FOREACH stage IN ARRAY ARRAY['sourcing','rfq_sent','quotes_received','quoted']::deal_status[] LOOP
        UPDATE deals SET status = stage WHERE id = fixture.id;
    END LOOP;
    DELETE FROM approvals WHERE deal_id = fixture.id;
    DELETE FROM email_messages WHERE deal_id = fixture.id AND category = 'buyer_mail';
    UPDATE rfqs SET status = 'quoted', sent_at = now() WHERE id = fixture_rfq.id;
    DELETE FROM supplier_quotes WHERE rfq_id = fixture_rfq.id;
    PERFORM aviation.set_agent_control('send', NULL, 'admin:1');
    PERFORM aviation.set_agent_limits(10000, 1000, 'admin:1');
    ASSERT aviation.set_agent_send_policy('{buyer_quote_reminder}', '{}', 'admin:1');
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed) VALUES ('ao-offer', 't-ao', 'supplier_quote', fixture.id, true);
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, raw_email_id, confidence)
    VALUES (fixture_rfq.id, 100, 'USD', 'NE', 'ao-offer', 1) RETURNING id INTO offer;
    INSERT INTO customer_quotes (deal_id, version, request_key, supplier_quote_id, cost, margin, price, currency, status,
        invoice_ninja_quote_id, gmail_draft_id, export_approved_at, export_approved_by)
    VALUES (fixture.id, 901, 'ao', offer, 100 * fixture.qty, 30 * fixture.qty, 130 * fixture.qty, 'USD', 'sent', 'inQuote', 'ao-draft', now(), 'agent:auto')
    RETURNING id INTO quote;

    -- Reminders: after 3 days, in our thread, twice, and never once the buyer wrote.
    INSERT INTO approvals (deal_id, message_type, gmail_draft_id, status, decided_at, decided_by, sent_at, gmail_message_id)
    VALUES (fixture.id, 'customer_quote', 'ao-draft', 'approved', now(), 'agent:auto', now() - interval '2 days', 'ao-sent');
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_buyer_quote_reminders(5)), 'too early';
    UPDATE approvals SET sent_at = now() - interval '4 days' WHERE gmail_draft_id = 'ao-draft';
    SELECT * INTO STRICT reminder FROM aviation.claim_buyer_quote_reminders(5);
    ASSERT reminder.gmail_id = 'ao-sent' AND reminder.body LIKE '%FI-' || fixture.id || '-V901%', reminder::text;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_buyer_quote_reminders(5)), 'claimed once';
    queued := aviation.record_buyer_quote_reminder(reminder.question_id, 'ao-r1');
    ASSERT (SELECT (status, message_type) FROM approvals WHERE id = queued)
        = ('approved'::text, 'buyer_quote_reminder'::text);
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_buyer_quote_reminders(5)), '3 days between reminders';
    UPDATE buyer_quote_reminders SET drafted_at = now() - interval '4 days';
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed) VALUES ('ao-po', 't-ao', 'buyer_mail', fixture.id, true);
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_buyer_quote_reminders(5)), 'the buyer answered';
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step LIKE 'Buyer: answer our quote%', step;

    -- Every value must equal our quote; one difference at a time goes to the operator and records nothing.
    good := jsonb_build_object('po_number', 'PO-1', 'part_number', part, 'quantity', fixture.qty, 'lines', 1,
        'total', (130 * fixture.qty)::text || '.00', 'currency', 'usd', 'authenticated', true);
    FOREACH bad IN ARRAY ARRAY[good || '{"authenticated":false}', good - 'authenticated', good || '{"total":"1"}', good || '{"total":null}',
        good || '{"quantity":99}', good || '{"part_number":"OTHER1"}', good || '{"part_number":null}', good || '{"lines":2}',
        good || '{"currency":"EUR"}', good || '{"currency":null}', good || '{"po_number":" "}'] LOOP
        n := n + 1;
        INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed) VALUES ('ao-bad-' || n, 't-ao', 'buyer_mail', fixture.id, true);
        INSERT INTO buyer_reply_reviews (gmail_id, deal_id) VALUES ('ao-bad-' || n, fixture.id);
        ASSERT aviation.record_buyer_message('ao-bad-' || n, NULL, NULL, NULL, bad) = 'order_mismatch', bad::text;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM buyer_purchase_orders WHERE deal_id = fixture.id);
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step = 'You: check the flagged message (last action)', step;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_order_steps(5));

    INSERT INTO buyer_reply_reviews (gmail_id, deal_id) VALUES ('ao-po', fixture.id);
    ASSERT aviation.record_buyer_message('ao-po', NULL, NULL, NULL, good) = 'order';
    ASSERT aviation.record_buyer_message('ao-po', NULL, NULL, NULL, good) IS NULL, 'read once';
    SELECT id INTO STRICT po FROM buyer_purchase_orders WHERE deal_id = fixture.id AND verified_by = 'agent:orders' AND po_number = 'PO-1';
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step = 'Agent: invoicing the buyer''s order PO-1', step;
    SELECT * INTO STRICT claimed FROM aviation.claim_order_steps(5);
    ASSERT (claimed.step, claimed.id) = ('convert'::text, po), claimed::text;
    UPDATE buyer_purchase_orders SET conversion_claimed_at = now() WHERE id = po;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_order_steps(5)), 'a conversion never starts twice';
    PERFORM aviation.complete_verified_buyer_po(po, 'inInvoice');
    SELECT id INTO STRICT spo FROM supplier_purchases WHERE buyer_purchase_order_id = po;

    -- The supplier order: within the limit, at the quoted price only.
    ASSERT aviation.routine_supplier_purchase(spo);
    PERFORM aviation.set_agent_limits(10000, 100 * fixture.qty - 1, 'admin:1');
    ASSERT NOT aviation.routine_supplier_purchase(spo), 'over the limit';
    ASSERT aviation.approve_panel_supplier_purchase(fixture.id, spo, 'v1', '1', 'agent:auto') IS NULL;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_order_steps(5));
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step LIKE 'You: approve the supplier order (USD %', step;
    PERFORM aviation.set_agent_limits(10000, NULL, 'admin:1');
    ASSERT NOT aviation.routine_supplier_purchase(spo), 'switched off';
    PERFORM aviation.set_agent_limits(10000, 100 * fixture.qty, 'admin:1');
    UPDATE supplier_quotes SET price = 101 WHERE id = offer;
    ASSERT NOT aviation.routine_supplier_purchase(spo), 'the supplier changed its price';
    UPDATE supplier_quotes SET price = 100, valid_until = now() - interval '1 day' WHERE id = offer;
    ASSERT NOT aviation.routine_supplier_purchase(spo), 'the offer expired';
    UPDATE supplier_quotes SET valid_until = NULL WHERE id = offer;
    ASSERT NOT EXISTS (SELECT FROM aviation.agent_supplier_order(spo)), 'only a claimed step';
    SELECT * INTO STRICT claimed FROM aviation.claim_order_steps(5);
    ASSERT (claimed.step, claimed.id) = ('issue'::text, spo), claimed::text;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_order_steps(5)), 'claimed for 15 minutes';
    ASSERT (SELECT (o.number, o.rfq_id, o.approved) FROM aviation.agent_supplier_order(spo) o) = ('FI-SPO-' || spo, fixture_rfq.id, false);
    ASSERT aviation.record_supplier_order_draft(spo, 'ao-spo') IS NULL, 'not approved yet';
    ASSERT aviation.approve_panel_supplier_purchase(fixture.id, spo, 'v1', '1', 'agent:auto') = spo;
    ASSERT (SELECT o.approved FROM aviation.agent_supplier_order(spo) o), 'a failed export can be resumed';
    UPDATE supplier_purchases SET invoice_ninja_purchase_order_id = 'inPO' WHERE id = spo;
    queued := aviation.record_supplier_order_draft(spo, 'ao-spo');
    ASSERT (SELECT (status, message_type) FROM approvals WHERE id = queued)
        = ('approved'::text, 'supplier_order'::text);
    ASSERT aviation.record_supplier_order_draft(spo, 'ao-spo-2') IS NULL, 'one order email';
    ASSERT NOT EXISTS (SELECT FROM aviation.agent_supplier_order(spo));
    UPDATE supplier_purchases SET agent_claimed_at = now() - interval '1 hour';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_order_steps(5)), 'ordered once';
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step LIKE 'You: record the supplier''s confirmation%', step;
END
$$;

ROLLBACK;
\echo 'Agent orders verified.'
