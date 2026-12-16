BEGIN;
DO $$
DECLARE
    buyer bigint;
    matched bigint;
    cheaper bigint;
    marketplace bigint;
    part bigint;
    prior bigint;
    request bigint;
    matched_rfq bigint;
    cheaper_rfq bigint;
    draft record;
BEGIN
    INSERT INTO aviation.contacts (company, email, type)
    VALUES ('Private Buyer', 'private-buyer@example.test', 'buyer') RETURNING id INTO buyer;
    INSERT INTO aviation.contacts (company, email, type)
    VALUES ('Matched Supplier', 'matched@example.test', 'supplier') RETURNING id INTO matched;
    INSERT INTO aviation.contacts (company, email, type)
    VALUES ('Cheaper Supplier', 'cheaper@example.test', 'supplier') RETURNING id INTO cheaper;
    INSERT INTO aviation.parts (part_number, aliases) VALUES ('SOURCE123', ARRAY['SOURCE-123'])
    RETURNING id INTO part;
    INSERT INTO aviation.deals (buyer_id, part_id, qty, source, source_request_id)
    VALUES (buyer, part, 1, 'test', 'sourcing-history') RETURNING id INTO prior;
    INSERT INTO aviation.deals (buyer_id, part_id, qty, condition, certs_required, source, source_request_id)
    VALUES (buyer, part, 2, 'NE', ARRAY['CoC'], 'test', 'sourcing-target') RETURNING id INTO request;
    INSERT INTO aviation.rfqs (deal_id, supplier_id, sent_at)
    VALUES (prior, matched, now()) RETURNING id INTO matched_rfq;
    INSERT INTO aviation.rfqs (deal_id, supplier_id, sent_at)
    VALUES (prior, cheaper, now()) RETURNING id INTO cheaper_rfq;
    INSERT INTO aviation.email_messages (gmail_id, thread_id)
    VALUES ('source-quote-a', 'source-thread-a'), ('source-quote-b', 'source-thread-b');
    INSERT INTO aviation.supplier_quotes (rfq_id, price, currency, condition, certs_offered, raw_email_id, confidence)
    VALUES (matched_rfq, 200, 'USD', 'NE', ARRAY['CoC'], 'source-quote-a', 0.99),
           (cheaper_rfq, 100, 'EUR', 'OH', ARRAY[]::text[], 'source-quote-b', 0.95);

    ASSERT (SELECT supplier_id FROM aviation.rank_suppliers(request, 1)) = matched;
    ASSERT (SELECT comparable_price FROM aviation.rank_suppliers(request, 1, 'USD')) = 200;
    ASSERT NOT EXISTS (SELECT 1 FROM aviation.prepare_supplier_rfqs(request));
    UPDATE aviation.deals SET status = 'sourcing' WHERE id = request;
    SELECT * INTO STRICT draft FROM aviation.prepare_supplier_rfqs(request, 1);
    ASSERT draft.supplier_email = 'matched@example.test';
    ASSERT draft.message LIKE '%SOURCE-123%' AND draft.message LIKE '%Quantity: 2%';
    ASSERT draft.message LIKE '%Condition: NE%' AND draft.message LIKE '%CoC%';
    ASSERT draft.message NOT LIKE '%private-buyer%' AND draft.message NOT LIKE '%cheaper@example.test%';
    ASSERT NOT EXISTS (SELECT 1 FROM aviation.prepare_supplier_rfqs(request, 1));
    -- A claim with no draft after 30 minutes is retried, 3 attempts in all (046).
    ASSERT aviation.set_agent_control('draft', NULL, 'admin:1') = 'draft';
    ASSERT NOT EXISTS (SELECT FROM aviation.approved_rfqs_awaiting_draft(20) a WHERE a.deal_id = request);
    UPDATE aviation.rfqs SET draft_claimed_at = now() - interval '31 minutes' WHERE id = draft.rfq_id;
    ASSERT EXISTS (SELECT FROM aviation.approved_rfqs_awaiting_draft(20) a WHERE a.deal_id = request);
    ASSERT (SELECT rfq_id FROM aviation.prepare_supplier_rfqs(request, 1)) = draft.rfq_id, 'stale claim retried';
    ASSERT (SELECT draft_attempts FROM aviation.rfqs WHERE id = draft.rfq_id) = 2;
    UPDATE aviation.rfqs SET draft_claimed_at = now() - interval '31 minutes', draft_attempts = 3 WHERE id = draft.rfq_id;
    ASSERT NOT EXISTS (SELECT FROM aviation.approved_rfqs_awaiting_draft(20) a WHERE a.deal_id = request);
    ASSERT NOT EXISTS (SELECT 1 FROM aviation.prepare_supplier_rfqs(request, 1)), 'after 3 attempts a person decides';
    UPDATE aviation.rfqs SET draft_claimed_at = NULL WHERE id = draft.rfq_id;
    ASSERT (SELECT rfq_id FROM aviation.prepare_supplier_rfqs(request, 1)) = draft.rfq_id;
    ASSERT aviation.record_supplier_draft(draft.rfq_id, 'r-fixture') = draft.rfq_id;
    ASSERT aviation.record_supplier_draft(draft.rfq_id, 'r-fixture') = draft.rfq_id;
    ASSERT aviation.record_supplier_draft(draft.rfq_id, 'r-conflict') IS NULL;
    ASSERT NOT EXISTS (SELECT 1 FROM aviation.prepare_supplier_rfqs(request, 1));
    ASSERT (SELECT count(*) FROM aviation.rfqs WHERE deal_id = request) = 1;
    UPDATE aviation.deals SET status = 'rfq_sent' WHERE id = request;
    UPDATE aviation.rfqs SET status = 'sent', sent_at = now() - interval '4 days'
    WHERE id = draft.rfq_id;
    ASSERT (SELECT count(*) FROM aviation.due_supplier_follow_ups(3, 2) WHERE rfq_id = draft.rfq_id) = 1;
    ASSERT NOT EXISTS (SELECT 1 FROM aviation.due_supplier_follow_ups(5, 2) WHERE rfq_id = draft.rfq_id);
    ASSERT aviation.record_supplier_follow_up(draft.rfq_id, 1) = draft.rfq_id;
    ASSERT aviation.record_supplier_follow_up(draft.rfq_id, 1) IS NULL;
    ASSERT NOT EXISTS (SELECT 1 FROM aviation.due_supplier_follow_ups(3, 1, now() + interval '4 days')
        WHERE rfq_id = draft.rfq_id);
    ASSERT aviation.record_supplier_reply(draft.rfq_id, 'sourcing-reply', 'wrong@example.test', 'no_bid') IS NULL;
    ASSERT aviation.record_supplier_reply(draft.rfq_id, 'sourcing-reply', 'matched@example.test', 'out_of_stock') = draft.rfq_id;
    ASSERT aviation.record_supplier_reply(draft.rfq_id, 'sourcing-reply', 'matched@example.test', 'out_of_stock') IS NULL;
    ASSERT NOT EXISTS (SELECT 1 FROM aviation.due_supplier_follow_ups(3, 2, now() + interval '4 days')
        WHERE rfq_id = draft.rfq_id);

    INSERT INTO aviation.owned_stock (part_id, lot_reference, available_quantity, condition)
    VALUES (part, 'fixture-available', 2, 'NE'), (part, 'fixture-empty', 0, 'NE');
    ASSERT (SELECT lot_reference FROM aviation.find_owned_stock('source - 123')) = 'fixture-available';
    ASSERT (SELECT buyer_id FROM aviation.find_historical_buyers('source-123')) = buyer;

    INSERT INTO aviation.contacts (company, email, type)
    VALUES ('Marketplace Supplier', 'marketplace@example.test', 'supplier') RETURNING id INTO marketplace;
    INSERT INTO aviation.deals (buyer_id, part_id, qty, condition, source, source_request_id)
    VALUES (buyer, part, 4, 'NE', 'test', 'sourcing-marketplace') RETURNING id INTO request;
    UPDATE aviation.deals SET status = 'sourcing' WHERE id = request;
    ASSERT NOT EXISTS (SELECT FROM aviation.prepare_supplier_rfqs(request, 5, 'USD', ARRAY[]::bigint[]));
    SELECT * INTO STRICT draft FROM aviation.prepare_supplier_rfqs(request, 5, 'USD', ARRAY[marketplace, marketplace, buyer]);
    ASSERT draft.supplier_email = 'marketplace@example.test';
    ASSERT draft.message LIKE '%Quantity: 4%' AND draft.message LIKE '%Condition: NE%';
    ASSERT draft.message LIKE '%lead time%' AND draft.message LIKE '%quote validity%';
    ASSERT NOT EXISTS (SELECT FROM aviation.prepare_supplier_rfqs(request, 5, 'USD', ARRAY[marketplace]));
    ASSERT (SELECT count(*) FROM aviation.rfqs WHERE deal_id = request) = 1;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_rfq_export(draft.rfq_id));
    ASSERT (SELECT email FROM aviation.lock_panel_rfq_registration(request, draft.rfq_id)) = 'marketplace@example.test',
        'an RFQ the agent claimed for an approved supplier needs no listing (045)';
    ASSERT aviation.record_deal_supplier_listing(request, 'Marketplace Supplier', 'marketplace@example.test', 'SOURCE-123', 'NE', 4) IS NOT NULL;
    ASSERT NOT EXISTS (SELECT FROM aviation.lock_panel_rfq_registration(prior, draft.rfq_id));
    ASSERT (SELECT email FROM aviation.lock_panel_rfq_registration(request, draft.rfq_id)) = 'marketplace@example.test';
    ASSERT EXISTS (SELECT FROM aviation.panel_rfq_vendor(request, draft.rfq_id, 'fixtureVendor'));
    ASSERT NOT EXISTS (SELECT FROM aviation.panel_rfq_vendor(request, draft.rfq_id, 'conflictingVendor'));
    ASSERT (SELECT rfq_number FROM aviation.claim_supplier_rfq_export(draft.rfq_id))
        = 'FI-RFQ-' || draft.rfq_id;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_rfq_export(draft.rfq_id));
    ASSERT aviation.record_supplier_rfq_export(draft.rfq_id, 'fixtureInvoiceNinjaRfq') = draft.rfq_id;
    ASSERT aviation.record_supplier_rfq_export(draft.rfq_id, 'conflictingRfq') IS NULL;
    ASSERT (SELECT external_id FROM aviation.claim_supplier_rfq_export(draft.rfq_id)) = 'fixtureInvoiceNinjaRfq';
END
$$;
ROLLBACK;
