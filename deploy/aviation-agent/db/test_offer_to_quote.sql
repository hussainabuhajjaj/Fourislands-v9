BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    fixture_rfq rfqs%ROWTYPE;
    stage deal_status;
    claimed record;
    first_chase bigint;
    offer bigint;
    cheaper bigint;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT * INTO STRICT fixture_rfq FROM rfqs WHERE deal_id = fixture.id;
    UPDATE deals SET condition = 'NE', certs_required = '{8130-3}' WHERE id = fixture.id;
    FOREACH stage IN ARRAY ARRAY['sourcing','rfq_sent']::deal_status[] LOOP
        UPDATE deals SET status = stage WHERE id = fixture.id;
    END LOOP;
    -- An RFQ that went out 4 days ago through the approval queue (the trigger queues the draft).
    UPDATE rfqs SET gmail_draft_id = 'rfq-draft-1' WHERE id = fixture_rfq.id;
    UPDATE approvals SET status = 'approved', decided_at = now(), decided_by = 'admin:1', sent_at = now() - interval '4 days',
        gmail_message_id = 'rfq-message-1' WHERE gmail_draft_id = 'rfq-draft-1';
    UPDATE rfqs SET status = 'sent', sent_at = now() - interval '4 days' WHERE id = fixture_rfq.id;
    ASSERT aviation.set_agent_control('draft', NULL, 'admin:1') = 'draft';

    -- 6. No reply after 3 days: one chase draft in the RFQ's thread, at most two, never while one waits for approval.
    SELECT * INTO STRICT claimed FROM aviation.claim_supplier_chases(10);
    ASSERT claimed.rfq_id = fixture_rfq.id AND claimed.supplier_email = 'supplier@example.test'
        AND claimed.gmail_message_id = 'rfq-message-1', claimed::text;
    ASSERT claimed.body LIKE 'Hello,%part number FIXTURE-001 (RFQ ' || fixture_rfq.id || '), quantity 2, sent on %', claimed.body;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_chases(10)), 'claimed once';
    ASSERT aviation.record_supplier_chase_draft(fixture_rfq.id, 'bad id!') IS NULL;
    first_chase := aviation.record_supplier_chase_draft(fixture_rfq.id, 'chase-1');
    ASSERT (SELECT (message_type, status) FROM approvals WHERE id = first_chase) = ('supplier_chase'::text, 'pending'::text);
    ASSERT (SELECT follow_up_count FROM rfqs WHERE id = fixture_rfq.id) = 1;
    UPDATE rfqs SET last_follow_up_at = now() - interval '4 days' WHERE id = fixture_rfq.id;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_chases(10)), 'not while a chase waits for approval';
    PERFORM aviation.decide_panel_approval(first_chase, 'rejected', 'admin:1');
    ASSERT (SELECT count(*) FROM aviation.claim_supplier_chases(10)) = 1, 'second chase';
    PERFORM aviation.record_supplier_chase_draft(fixture_rfq.id, 'chase-2');
    UPDATE rfqs SET last_follow_up_at = now() - interval '4 days' WHERE id = fixture_rfq.id;
    PERFORM aviation.decide_panel_approval((SELECT id FROM approvals WHERE gmail_draft_id = 'chase-2'), 'rejected', 'admin:1');
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_chases(10)), 'two chases at most';

    -- 3. Rejected drafts are deleted in Gmail once; 404 means already gone; anything else is recorded as failed.
    ASSERT (SELECT array_agg(gmail_draft_id ORDER BY id) FROM aviation.claim_rejected_drafts(10)) = '{chase-1,chase-2}';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_rejected_drafts(10)), 'claimed once';
    ASSERT aviation.record_draft_cleanup(first_chase, 204) = 'deleted';
    ASSERT aviation.record_draft_cleanup(first_chase, 204) IS NULL, 'recorded once';
    ASSERT aviation.record_draft_cleanup((SELECT id FROM approvals WHERE gmail_draft_id = 'chase-2'), 404) = 'gone';
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'draft_discarded' AND output->>'gmail_draft_id' = 'chase-1');
    ASSERT (SELECT draft_cleanup FROM approvals WHERE gmail_draft_id = 'rfq-draft-1') IS NULL, 'approved drafts are never touched';

    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed) VALUES
        ('oq-1', 't-oq', 'supplier_quote', fixture.id, true), ('oq-2', 't-oq', 'supplier_quote', fixture.id, true),
        ('oq-3', 't-oq', 'supplier_quote', fixture.id, true);
    -- 1. An offer from a colleague's address waits until the operator accepts the sender; then it can be priced.
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, certs_offered, valid_until, raw_email_id, confidence, review_reasons)
    VALUES (fixture_rfq.id, 1000, 'USD', 'NE', '{8130-3}', now() + interval '30 days', 'oq-1', 0, '{colleague_address}')
    RETURNING id INTO offer;
    ASSERT aviation.accept_offer_sender(fixture.id, offer, 'agent:x') IS NULL, 'operators only';
    ASSERT aviation.accept_offer_sender(fixture.id + 1, offer, 'admin:1') IS NULL, 'offer of another deal';
    ASSERT aviation.accept_offer_sender(fixture.id, offer, 'admin:1') = offer;
    ASSERT (SELECT (review_reasons, confidence) FROM supplier_quotes WHERE id = offer) = ('{}'::text[], 1::numeric);
    ASSERT (SELECT status FROM rfqs WHERE id = fixture_rfq.id) = 'quoted';
    ASSERT (SELECT status FROM deals WHERE id = fixture.id) = 'quotes_received';
    ASSERT aviation.accept_offer_sender(fixture.id, offer, 'admin:1') IS NULL, 'once';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_chases(10)), 'a quoted RFQ is not chased';

    -- 7. A clean offer is priced into a buyer quote draft only within the buyer's target; no stated MOQ is no minimum.
    INSERT INTO margin_rules (currency, margin_rate, approved) VALUES ('USD', 0.15, true);
    ASSERT aviation.quote_margin_input(fixture.id, offer, 'USD', 2) IS NOT NULL, 'missing MOQ does not block pricing';
    UPDATE deals SET buyer_target_unit_price = 1100, buyer_target_currency = 'USD' WHERE id = fixture.id;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_auto_buyer_quotes(10)), '1000 is above 1100 / 1.15 = 956.52';
    UPDATE deals SET buyer_target_unit_price = 1200 WHERE id = fixture.id;
    SELECT * INTO STRICT claimed FROM aviation.claim_auto_buyer_quotes(10);
    ASSERT (claimed.deal_id, claimed.supplier_quote_id, claimed.request_key, claimed.quote_currency, claimed.currency_places)
        = (fixture.id, offer, 'auto-offer-' || offer, 'USD'::text, 2), claimed::text;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_auto_buyer_quotes(10)), 'claimed once';
    ASSERT aviation.record_auto_buyer_quote(offer, NULL, 'no margin rule') = 'failed: no margin rule';
    ASSERT aviation.record_auto_buyer_quote(offer, 5, NULL) IS NULL, 'recorded once';
    -- A cheaper clean offer is tried next; a flagged one never.
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, certs_offered, valid_until, raw_email_id, confidence, review_reasons)
    VALUES (fixture_rfq.id, 800, 'USD', 'NE', '{8130-3}', now() + interval '30 days', 'oq-2', 0, '{price_basis}'),
           (fixture_rfq.id, 900, 'USD', 'NE', '{8130-3}', now() + interval '30 days', 'oq-3', 1, '{}');
    SELECT id INTO cheaper FROM supplier_quotes WHERE rfq_id = fixture_rfq.id AND price = 900;
    ASSERT (SELECT supplier_quote_id FROM aviation.claim_auto_buyer_quotes(10)) = cheaper;
    ASSERT aviation.record_auto_buyer_quote(cheaper, 5, NULL) = 'drafted';
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'buyer_quote_drafted' AND (input->>'supplier_quote_id')::bigint = cheaper);
    ASSERT aviation.set_agent_control('shadow', NULL, 'admin:1') = 'shadow';
    UPDATE supplier_quotes SET auto_quote_result = NULL, auto_quote_claimed_at = NULL WHERE id = cheaper;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_auto_buyer_quotes(10)), 'nothing in shadow mode';

    -- 045. An RFQ the agent claimed for an approved supplier goes to Invoice Ninja even after the first RFQs went out
    -- and without a listing that shows quantity; an unclaimed one still needs the listing.
    INSERT INTO contacts (company, email, type) VALUES ('Second Supplier', 'second@example.test', 'supplier'),
        ('Third Supplier', 'third@example.test', 'supplier');
    INSERT INTO rfqs (deal_id, supplier_id, draft_claimed_at)
    SELECT fixture.id, id, CASE WHEN email = 'second@example.test' THEN now() END FROM contacts
    WHERE email IN ('second@example.test', 'third@example.test');
    SELECT r.* INTO STRICT fixture_rfq FROM rfqs r JOIN contacts c ON c.id = r.supplier_id WHERE c.email = 'second@example.test';
    ASSERT (SELECT status FROM deals WHERE id = fixture.id) = 'quotes_received';
    ASSERT (SELECT email FROM aviation.lock_panel_rfq_registration(fixture.id, fixture_rfq.id)) = 'second@example.test';
    ASSERT (SELECT supplier_email FROM aviation.panel_rfq_vendor(fixture.id, fixture_rfq.id, 'vendorSecond')) = 'second@example.test';
    SELECT * INTO STRICT claimed FROM aviation.claim_supplier_rfq_export(fixture_rfq.id);
    ASSERT (claimed.vendor_id, claimed.rfq_number) = ('vendorSecond'::text, 'FI-RFQ-' || fixture_rfq.id), claimed::text;
    ASSERT NOT EXISTS (SELECT FROM aviation.lock_panel_rfq_registration(fixture.id,
        (SELECT r.id FROM rfqs r JOIN contacts c ON c.id = r.supplier_id WHERE c.email = 'third@example.test'))),
        'unclaimed RFQ still needs a qualifying listing';
END
$$;

ROLLBACK;
\echo 'Offer to buyer quote verified.'
