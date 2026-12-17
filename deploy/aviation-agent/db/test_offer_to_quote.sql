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

    -- 063. That run also recorded the silence, once, and the board asks for another supplier.
    ASSERT (SELECT count(*) FROM audit_log WHERE deal_id = fixture.id AND action = 'supplier_no_answer'
            AND output->>'note' LIKE '%no answer from supplier@example.test after 2 reminder(s)') = 1, 'no answer is recorded';
    ASSERT aviation.record_unanswered_rfqs() = 0, 'recorded once';
    ASSERT (SELECT b.next_step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id) LIKE 'Agent: no supplier left to wait for; searching for others on%', '064';
    DELETE FROM audit_log WHERE deal_id = fixture.id AND action = 'supplier_no_answer';
    -- An RFQ sent by hand: its Gmail message is only in the audit log (059), and it is chased all the same.
    UPDATE approvals SET gmail_message_id = NULL WHERE gmail_draft_id = 'rfq-draft-1';
    UPDATE rfqs SET follow_up_count = 0, last_follow_up_at = NULL, chase_claimed_at = NULL WHERE id = fixture_rfq.id;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_chases(10)), 'no known email: nothing to reply to';
    ASSERT (SELECT count(*) FROM audit_log WHERE deal_id = fixture.id AND action = 'supplier_no_answer') = 1, 'so the silence is recorded';
    INSERT INTO audit_log (deal_id, actor, action, input) VALUES (fixture.id, 'agent:mailbox', 'supplier_rfq_sent',
        jsonb_build_object('rfq_id', fixture_rfq.id, 'gmail_id', 'hand-message-1'));
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_chases(10)), 'no chase once the silence is recorded';
    DELETE FROM audit_log WHERE deal_id = fixture.id AND action = 'supplier_no_answer';
    ASSERT (SELECT c.gmail_message_id FROM aviation.claim_supplier_chases(10) c) = 'hand-message-1', 'hand-sent RFQ is chased';
    DELETE FROM audit_log WHERE deal_id = fixture.id AND action IN ('supplier_no_answer', 'supplier_rfq_sent');
    -- A reply without a price, then 3 quiet days, is recorded too.
    UPDATE approvals SET gmail_message_id = 'rfq-message-1' WHERE gmail_draft_id = 'rfq-draft-1';
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id) VALUES ('reply-no-price', 'reply-no-price', 'supplier_mail', fixture.id);
    INSERT INTO supplier_reply_reviews (gmail_id, deal_id, rfq_id, outcome, reviewed_at)
    VALUES ('reply-no-price', fixture.id, fixture_rfq.id, 'needs_review', now() - interval '2 days');
    ASSERT aviation.record_unanswered_rfqs() = 0, 'still waiting after the reply';
    UPDATE supplier_reply_reviews SET reviewed_at = now() - interval '4 days' WHERE gmail_id = 'reply-no-price';
    ASSERT aviation.record_unanswered_rfqs() = 1, 'silent after a reply without a price';
    ASSERT (SELECT output->>'note' FROM audit_log WHERE deal_id = fixture.id AND action = 'supplier_no_answer') LIKE '%no price from%';
    DELETE FROM audit_log WHERE deal_id = fixture.id AND action = 'supplier_no_answer';
    DELETE FROM supplier_reply_reviews WHERE gmail_id = 'reply-no-price';
    DELETE FROM email_messages WHERE gmail_id = 'reply-no-price';
    UPDATE rfqs SET follow_up_count = 2, last_follow_up_at = now(), chase_claimed_at = NULL WHERE id = fixture_rfq.id;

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
    UPDATE margin_rules SET approved = false;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_auto_buyer_quotes(10)), '061: no margin rule, the offer waits';
    ASSERT (SELECT next_step FROM aviation.panel_agent_board() WHERE id = fixture.id)
        = 'You: the agent could not price the offer (no margin rule for this buyer in USD)',
        (SELECT next_step FROM aviation.panel_agent_board() WHERE id = fixture.id);
    INSERT INTO margin_rules (currency, margin_rate, approved) VALUES ('USD', 0.15, true);
    ASSERT aviation.quote_margin_input(fixture.id, offer, 'USD', 2) IS NOT NULL, 'missing MOQ does not block pricing';
    -- 062. One deal's markup replaces the rule's rate and nothing else; operators only, never below 15%.
    ASSERT NOT EXISTS (SELECT FROM aviation.set_deal_markup(fixture.id, 14.99, 'admin:1')), 'below the floor';
    ASSERT NOT EXISTS (SELECT FROM aviation.set_deal_markup(fixture.id, 25, 'agent:x')), 'operators only';
    SELECT * INTO STRICT claimed FROM aviation.set_deal_markup(fixture.id, 22.5, 'admin:1');
    ASSERT claimed.id = fixture.id AND claimed.quote_id IS NULL, 'no waiting quote to price again';
    ASSERT aviation.panel_deal_markup(fixture.id) = '22.5';
    ASSERT (aviation.quote_margin_input(fixture.id, offer, 'USD', 2)->'rules'->0->>'margin_rate')::numeric = 0.225;
    DECLARE waiting bigint;
    BEGIN
        INSERT INTO customer_quotes (deal_id, version, request_key, supplier_quote_id, cost, margin, price, currency)
        VALUES (fixture.id, 902, 'auto-offer-y', offer, 2000.00, 450.00, 2450.00, 'USD') RETURNING id INTO waiting;
        SELECT * INTO STRICT claimed FROM aviation.set_deal_markup(fixture.id, 20, 'admin:1');
        ASSERT (claimed.quote_id, claimed.supplier_quote_id, claimed.currency_places) = (waiting, offer, 2), claimed::text;
        UPDATE customer_quotes SET request_key = 'negotiation-1' WHERE id = waiting;
        ASSERT (SELECT quote_id IS NULL FROM aviation.set_deal_markup(fixture.id, 20, 'admin:1')), 'a negotiated price stays';
        RAISE EXCEPTION USING errcode = 'FI062';
    EXCEPTION WHEN SQLSTATE 'FI062' THEN NULL;
    END;
    PERFORM aviation.set_deal_markup(fixture.id, NULL, 'admin:1');
    ASSERT (aviation.quote_margin_input(fixture.id, offer, 'USD', 2)->'rules'->0->>'margin_rate')::numeric = 0.15, 'standard again';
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

    -- 061. One approval: the agent issues the quote, the email needs no second approval, sending marks it and the deal.
    DECLARE
        buyer_quote bigint;
        step record;
        board text;
    BEGIN
        UPDATE supplier_quotes SET supplier_note = 'ships from Dubai' WHERE id = cheaper;
        INSERT INTO customer_quotes (deal_id, version, request_key, supplier_quote_id, cost, margin, price, currency, margin_rule_id)
        SELECT fixture.id, 901, 'auto-offer-x', cheaper, 1800.00, 270.00, 2070.00, 'USD', max(id) FROM margin_rules RETURNING id INTO buyer_quote;
        ASSERT NOT EXISTS (SELECT FROM aviation.claim_customer_quote_steps(10)), 'nothing before the operator approves';
        SELECT next_step INTO board FROM aviation.panel_agent_board() WHERE id = fixture.id;
        ASSERT board = 'You: approve buyer quote V901 (USD 2070.00; supplier says: ships from Dubai)', board;
        ASSERT NOT EXISTS (SELECT FROM aviation.approved_quote_target(buyer_quote)), 'not approved yet';
        ASSERT aviation.approve_panel_buyer_quote(fixture.id, buyer_quote, 'agent:x') IS NULL, 'only an operator approves';
        ASSERT aviation.approve_panel_buyer_quote(fixture.id, buyer_quote, 'admin:1') = buyer_quote;
        SELECT * INTO STRICT step FROM aviation.claim_customer_quote_steps(10);
        ASSERT step.quote_id = buyer_quote AND step.step = 'export', step::text;
        ASSERT NOT EXISTS (SELECT FROM aviation.claim_customer_quote_steps(10)), 'claimed once';
        ASSERT aviation.record_customer_quote_gmail(buyer_quote, 'quote-draft-1') IS NULL, 'no draft before Laravel claimed it';
        UPDATE customer_quotes SET invoice_ninja_claimed_at = now(), invoice_ninja_quote_id = 'ninjaQ', gmail_claimed_at = now() WHERE id = buyer_quote;
        ASSERT aviation.record_customer_quote_gmail(buyer_quote, 'quote-draft-1') = buyer_quote;
        ASSERT (SELECT (status, decided_by) FROM approvals WHERE gmail_draft_id = 'quote-draft-1') = ('approved'::text, 'admin:1'::text);
        UPDATE approvals SET send_claimed_at = now() WHERE gmail_draft_id = 'quote-draft-1';
        ASSERT aviation.record_approval_send((SELECT id FROM approvals WHERE gmail_draft_id = 'quote-draft-1'), 'quote-message-1', NULL) IS NOT NULL;
        ASSERT (SELECT status FROM customer_quotes WHERE id = buyer_quote) = 'sent';
        ASSERT (SELECT status FROM deals WHERE id = fixture.id) = 'quoted';
        ASSERT EXISTS (SELECT FROM audit_log WHERE deal_id = fixture.id AND action = 'buyer_quote_sent');
        INSERT INTO invoice_ninja_clients (buyer_id, currency, client_id, currency_id, approved_at) VALUES (fixture.buyer_id, 'USD', 'clientX', '1', now())
            ON CONFLICT (buyer_id, currency) DO UPDATE SET client_id = 'clientX';
        SELECT * INTO STRICT step FROM aviation.claim_customer_quote_steps(10);
        ASSERT step.quote_id = buyer_quote AND step.step = 'mark-sent', step::text;
        ASSERT (SELECT quote_number FROM aviation.customer_quote_to_mark_sent(buyer_quote)) = 'FI-' || fixture.id || '-V901';
        ASSERT aviation.record_customer_quote_marked_sent(buyer_quote) = buyer_quote;
        UPDATE customer_quotes SET agent_claimed_at = NULL WHERE id = buyer_quote;
        ASSERT NOT EXISTS (SELECT FROM aviation.claim_customer_quote_steps(10)), 'done';
        RAISE EXCEPTION USING errcode = 'FI061';  -- undo this block; the checks below need the deal as it was
    EXCEPTION WHEN SQLSTATE 'FI061' THEN NULL;
    END;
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
