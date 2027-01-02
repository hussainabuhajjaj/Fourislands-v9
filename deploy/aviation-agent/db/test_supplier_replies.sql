BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    fixture_rfq rfqs%ROWTYPE;
    stage deal_status;
    offer supplier_quotes%ROWTYPE;
    quote jsonb := '{"outcome":"quote","price":"8695.00","currency":"USD","price_basis":null,"condition":null,
        "certificates":[],"lead_time_days":90,"quantity_available":null,"moq":null,
        "note":"asks for aircraft details to confirm"}';
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT * INTO STRICT fixture_rfq FROM rfqs WHERE deal_id = fixture.id;
    UPDATE deals SET condition = 'NE', certs_required = '{8130-3}', alternate_conditions = '{SV}' WHERE id = fixture.id;
    FOREACH stage IN ARRAY ARRAY['sourcing','rfq_sent']::deal_status[] LOOP
        UPDATE deals SET status = stage WHERE id = fixture.id;
    END LOOP;
    UPDATE rfqs SET sent_at = now(), status = 'sent' WHERE id = fixture_rfq.id;
    -- What the mailbox agent (029) leaves behind for supplier mail.
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed) VALUES
        ('sr-flagged', 't-sr-flagged', 'supplier_mail', fixture.id, true), ('sr-clean', 't-sr-clean', 'supplier_mail', fixture.id, true),
        ('sr-ask', 't-sr-ask', 'supplier_mail', fixture.id, true), ('sr-stranger', 't-sr-stranger', 'supplier_mail', fixture.id, true),
        ('sr-buyer', 't-sr-buyer', 'buyer_mail', fixture.id, true);

    -- Nothing is claimed while agents are paused or in shadow mode; each supplier message once.
    ASSERT aviation.set_agent_control('shadow', NULL, 'admin:1') = 'shadow';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_replies(10));
    ASSERT aviation.set_agent_control('draft', NULL, 'admin:1') = 'draft';
    ASSERT (SELECT array_agg(gmail_id ORDER BY gmail_id) FROM aviation.claim_supplier_replies(10))
        = '{sr-ask,sr-clean,sr-flagged,sr-stranger}', 'only supplier mail';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_replies(10));

    -- A price with open terms (like "$8695.00, ETA 60-90 days, please supply aircraft details") is recorded but flagged.
    ASSERT aviation.record_supplier_reply_reading('sr-flagged', 't-sr-flagged', ' Supplier@Example.test ', quote, NULL) = 'quote_needs_review';
    SELECT q.* INTO STRICT offer FROM supplier_quotes q JOIN supplier_reply_reviews v ON v.quote_id = q.id WHERE v.gmail_id = 'sr-flagged';
    ASSERT offer.price = 8695.00 AND offer.currency = 'USD' AND offer.lead_time_days = 90 AND offer.confidence = 0, offer::text;
    ASSERT offer.review_reasons = '{price_basis,condition,certificates}', offer.review_reasons::text;
    ASSERT (SELECT review_reasons LIKE '%Supplier: asks for aircraft details%' FROM aviation.panel_supplier_offers(fixture.id) WHERE id = offer.id);
    ASSERT (SELECT category FROM email_messages WHERE gmail_id = 'sr-flagged') = 'supplier_quote';
    ASSERT (SELECT status FROM deals WHERE id = fixture.id) = 'rfq_sent', 'a flagged offer does not advance the deal';
    ASSERT aviation.record_supplier_reply_reading('sr-flagged', 't-sr-flagged', 'supplier@example.test', quote, NULL) IS NULL, 'read once';

    -- A complete offer in an accepted alternate condition advances the deal and can be priced.
    ASSERT aviation.record_supplier_reply_reading('sr-clean', 't-sr-clean', 'supplier@example.test', quote
        || '{"price":"4100","price_basis":"each","condition":"SV","certificates":["FAA 8130-3"],"quantity_available":2,"note":null}',
        NULL) = 'quote';
    ASSERT (SELECT status FROM deals WHERE id = fixture.id) = 'quotes_received';
    ASSERT (SELECT status FROM rfqs WHERE id = fixture_rfq.id) = 'quoted';

    -- "Our price is final" keeps the latest offer and asks nothing more (049); the reader takes a thread oldest first.
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed, received_at) VALUES
        ('sr-final2', 't-sr-final', 'supplier_mail', fixture.id, true, now() - interval '1 hour'),
        ('sr-final', 't-sr-final', 'supplier_mail', fixture.id, true, now() - interval '2 hours');
    ASSERT (SELECT array_agg(gmail_id) FROM aviation.claim_supplier_replies(10)) = '{sr-final}', 'oldest in the thread first';
    ASSERT aviation.record_supplier_reply_reading('sr-final', 't-sr-final', 'supplier@example.test',
        '{"outcome":"final_offer","note":"The price already quoted will be our final offer."}', NULL) = 'final_offer';
    ASSERT (SELECT quote_id FROM supplier_reply_reviews WHERE gmail_id = 'sr-final')
        = (SELECT quote_id FROM supplier_reply_reviews WHERE gmail_id = 'sr-clean'), 'the latest offer stands';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_follow_ups(10) f WHERE f.gmail_id = 'sr-final'), 'no new price request';
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'supplier_reply_recorded' AND input->>'gmail_id' = 'sr-final');
    ASSERT (SELECT array_agg(gmail_id) FROM aviation.claim_supplier_replies(10)) = '{sr-final2}', 'then the newer one';
    ASSERT aviation.record_supplier_reply_reading('sr-final2', 't-sr-final', 'supplier@example.test', '{"outcome":"other"}', NULL) = 'needs_review';
    UPDATE supplier_reply_reviews SET follow_up_claimed_at = NULL WHERE follow_up_draft_id IS NULL;  -- the checks below claim them

    -- A question waits for the operator; a sender without an RFQ on the deal is not recorded.
    ASSERT aviation.record_supplier_reply_reading('sr-ask', 't-sr-ask', 'supplier@example.test',
        '{"outcome":"question","note":"which aircraft?"}', NULL) = 'needs_review';
    ASSERT aviation.record_supplier_reply_reading('sr-stranger', 't-sr-stranger', 'other@elsewhere.test', quote, NULL) = 'not_eligible';
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'supplier_reply_needs_review' AND input->>'gmail_id' = 'sr-ask');
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'supplier_reply_needs_review' AND input->>'gmail_id' = 'sr-stranger'),
        'a sender without an RFQ reaches the operator (049)';
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'supplier_reply_recorded' AND input->>'gmail_id' = 'sr-clean');

    -- A colleague at the supplier's company may answer: same domain, exactly one open RFQ there; flagged for the operator.
    UPDATE rfqs SET status = 'sent' WHERE id = fixture_rfq.id;
    INSERT INTO email_messages VALUES ('sr-colleague2', 't-sr-colleague2', 'supplier_mail', fixture.id, true);
    PERFORM aviation.claim_supplier_replies(10);
    ASSERT aviation.record_supplier_reply_reading('sr-colleague2', 't-sr-colleague2', 'stores@example.test', quote, NULL) = 'quote_needs_review';
    ASSERT (SELECT NOT 'colleague_address' = ANY (q.review_reasons) FROM supplier_quotes q JOIN supplier_reply_reviews v
            ON v.quote_id = q.id WHERE v.gmail_id = 'sr-colleague2');

    -- Each recorded offer gets one follow-up draft: missing terms asked from the deal's own terms, then the price negotiated.
    INSERT INTO email_messages VALUES ('sr-high', 't-sr-high', 'supplier_mail', fixture.id, true);
    PERFORM aviation.claim_supplier_replies(10);
    ASSERT aviation.record_supplier_reply_reading('sr-high', 't-sr-high', 'supplier@example.test', quote
        || '{"price":"5000","price_basis":"each","condition":"NE","certificates":["8130-3"],"note":null}', NULL) = 'quote';
    ASSERT aviation.set_agent_control('shadow', NULL, 'admin:1') = 'shadow';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_follow_ups(10));
    ASSERT aviation.set_agent_control('draft', NULL, 'admin:1') = 'draft';
    ASSERT (SELECT array_agg(gmail_id ORDER BY gmail_id) FROM aviation.claim_supplier_follow_ups(10))
        = '{sr-clean,sr-colleague2,sr-flagged,sr-high}', 'offers only, not questions or strangers';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_follow_ups(10)), 'claimed once';
    DECLARE body text := aviation.supplier_follow_up_body('sr-flagged');
    BEGIN
        ASSERT body LIKE 'Hello,%RFQ ' || fixture_rfq.id || ').%' , body;
        ASSERT body LIKE '%1. Is USD 8695.00 the price per unit or for the full quantity of ' || fixture.qty || '?%', body;
        ASSERT body LIKE '%2. The condition of the parts (we require NE (also acceptable: SV)).%', body;
        ASSERT body LIKE '%3. That each unit comes with 8130-3.%4. How long your quote is valid.%', body;
        ASSERT body LIKE '%Please let us know your best price for the quantity of ' || fixture.qty || '.', 'no figure without a per-unit basis';
    END;
    ASSERT aviation.supplier_follow_up_body('sr-high') LIKE
        '%We have received a lower offer of USD 4100 per unit for the same part. Can you match or improve on it?',
        aviation.supplier_follow_up_body('sr-high');
    ASSERT aviation.supplier_follow_up_body('sr-clean') NOT LIKE '%lower offer%', 'the cheapest offer is not told about itself';
    ASSERT aviation.supplier_follow_up_body('sr-clean') LIKE E'%please confirm:\n1. How long your quote is valid.\n\n%', 'only validity is missing';

    -- The draft joins the approval queue and is never auto-approved.
    PERFORM aviation.set_agent_send_policy('{intake_acknowledgement,supplier_rfq}', '{}', 'admin:1');
    ASSERT aviation.record_supplier_follow_up_draft('sr-flagged', 'bad id!') IS NULL;
    ASSERT aviation.record_supplier_follow_up_draft('sr-flagged', 'draft-sr-1') IS NOT NULL;
    ASSERT (SELECT (message_type, status) FROM approvals WHERE gmail_draft_id = 'draft-sr-1') = ('supplier_follow_up'::text, 'pending'::text);
    ASSERT aviation.record_supplier_follow_up_draft('sr-flagged', 'draft-sr-2') IS NULL, 'one draft per offer';
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'supplier_follow_up_drafted' AND input->>'gmail_id' = 'sr-flagged');

    -- Buyer emails on an unquoted deal give the aircraft and a target price; only values with a clear basis count.
    INSERT INTO email_messages VALUES ('bc-1', 't-bc', 'buyer_mail', fixture.id, true), ('bc-2', 't-bc', 'buyer_mail', fixture.id, true),
        ('bc-3', 't-bc', 'buyer_mail', fixture.id, true);
    ASSERT aviation.set_agent_control('shadow', NULL, 'admin:1') = 'shadow';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_buyer_context(10));
    ASSERT aviation.set_agent_control('draft', NULL, 'admin:1') = 'draft';
    -- One buyer message per deal per run, oldest first (049).
    ASSERT (SELECT count(*) FROM aviation.claim_buyer_context(10) c WHERE c.deal_id = fixture.id) = 1;
    WHILE EXISTS (SELECT FROM aviation.claim_buyer_context(10)) LOOP END LOOP;  -- other fixture buyer mail first
    ASSERT (SELECT count(*) FROM buyer_context_reviews WHERE gmail_id IN ('bc-1', 'bc-2', 'bc-3')) = 3;
    ASSERT aviation.record_buyer_context('bc-1', '{"aircraft":null,"target_price":"99","currency":"USD","price_basis":null}', NULL)
        = CASE WHEN fixture.qty = 1 THEN 'recorded' ELSE 'nothing' END, 'no basis counts only for one unit';
    ASSERT aviation.record_buyer_context('bc-2', '{"aircraft":" Cessna  210 ","target_price":"8416","currency":"usd","price_basis":"each"}', NULL) = 'recorded';
    ASSERT (SELECT (aircraft, buyer_target_unit_price, buyer_target_currency) FROM deals WHERE id = fixture.id)
        = ('Cessna 210'::text, 8416::numeric, 'USD'::text);
    ASSERT aviation.record_buyer_context('bc-3', NULL, 'gmail message unavailable') = 'failed';
    ASSERT aviation.record_buyer_context('bc-2', '{}', NULL) IS NULL, 'read once';
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'buyer_context_recorded' AND input->>'gmail_id' = 'bc-2');

    -- The follow-up answers the aircraft question and asks for the most we can pay: 8416 / 1.15 = 7318.26.
    DECLARE body text := aviation.supplier_follow_up_body('sr-flagged');
    BEGIN
        ASSERT body LIKE E'%(RFQ ' || fixture_rfq.id || E').\n\nThe parts are for a Cessna 210.\n%', body;
        ASSERT body LIKE '%To proceed, we need a price of USD 7318.26 per unit or lower. Can you meet it?', body;
    END;
    ASSERT aviation.supplier_follow_up_body('sr-high') NOT LIKE '%Cessna%', 'no aircraft question, no answer';
    ASSERT aviation.supplier_follow_up_body('sr-high') LIKE '%lower offer of USD 4100%', 'already under target: competing offer';
    UPDATE deals SET buyer_target_currency = 'EUR' WHERE id = fixture.id;
    ASSERT aviation.supplier_follow_up_body('sr-flagged') LIKE '%best price%', 'a target in another currency is not used';
    UPDATE deals SET buyer_target_currency = 'USD' WHERE id = fixture.id;

    -- A reply without a price that answers our questions completes the supplier's latest offer and gets its own follow-up.
    INSERT INTO email_messages VALUES ('sr-open', 't-sr-open', 'supplier_mail', fixture.id, true),
        ('sr-thanks', 't-sr-thanks', 'supplier_mail', fixture.id, true), ('sr-clarify', 't-sr-clarify', 'supplier_mail', fixture.id, true),
        ('sr-open2', 't-sr-open2', 'supplier_mail', fixture.id, true), ('sr-total', 't-sr-total', 'supplier_mail', fixture.id, true);
    PERFORM aviation.claim_supplier_replies(10);
    ASSERT aviation.record_supplier_reply_reading('sr-open', 't-sr-open', 'supplier@example.test', quote, NULL) = 'quote_needs_review';
    ASSERT aviation.record_supplier_reply_reading('sr-thanks', 't-sr-thanks', 'supplier@example.test',
        '{"outcome":"other","certificates":[],"note":null}', NULL) = 'needs_review', 'no terms, nothing to update';
    -- 087: a reply flagged without a note shows the supplier's own words; a note is never replaced.
    ASSERT (SELECT note FROM supplier_reply_reviews WHERE gmail_id = 'sr-thanks') IS NULL, 'nothing to show';
    UPDATE supplier_reply_reviews SET outcome = 'claimed' WHERE gmail_id = 'sr-thanks';
    ASSERT aviation.record_supplier_reply_reading('sr-thanks', 't-sr-thanks', 'supplier@example.test',
        '{"outcome":"other","certificates":[],"note":null,"opening":"We will check and revert."}', NULL) = 'needs_review';
    ASSERT (SELECT output->>'note' FROM audit_log WHERE input->>'gmail_id' = 'sr-thanks' ORDER BY id DESC LIMIT 1)
        = 'the supplier wrote: "We will check and revert."';
    UPDATE supplier_reply_reviews SET outcome = 'claimed' WHERE gmail_id = 'sr-thanks';
    ASSERT aviation.record_supplier_reply_reading('sr-thanks', 't-sr-thanks', 'supplier@example.test',
        '{"outcome":"other","certificates":[],"note":"Asks for a form.","opening":"Hello"}', NULL) = 'needs_review';
    ASSERT (SELECT note FROM supplier_reply_reviews WHERE gmail_id = 'sr-thanks') = 'Asks for a form.';
    ASSERT aviation.record_supplier_reply_reading('sr-clarify', 't-sr-clarify', 'supplier@example.test',
        '{"outcome":"other","price":null,"price_basis":"each","condition":"NE","certificates":["8130-3"],"valid_days":30,"note":null}',
        NULL) = 'quote', 'every flag answered';
    SELECT q.* INTO STRICT offer FROM supplier_quotes q JOIN supplier_reply_reviews v ON v.quote_id = q.id WHERE v.gmail_id = 'sr-open';
    ASSERT (SELECT quote_id FROM supplier_reply_reviews WHERE gmail_id = 'sr-clarify') = offer.id, 'same offer, no new one';
    ASSERT offer.price = 8695.00 AND offer.condition = 'NE' AND offer.certs_offered = '{8130-3}' AND offer.review_reasons = '{}'
        AND offer.supplier_note IS NULL AND offer.lead_time_days = 90 AND offer.confidence = 1, offer::text;
    ASSERT offer.valid_until BETWEEN now() + interval '29 days' AND now() + interval '31 days', offer.valid_until::text;
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'supplier_reply_recorded' AND input->>'gmail_id' = 'sr-clarify'
                   AND (output->>'clarified')::boolean);
    ASSERT (SELECT array_agg(gmail_id) FROM aviation.claim_supplier_follow_ups(10)) @> '{sr-clarify}';
    ASSERT aviation.supplier_follow_up_body('sr-clarify') LIKE
        E'%(RFQ ' || fixture_rfq.id || E').\n\nTo proceed, we need a price of USD 7318.26 per unit or lower. Can you meet it?%',
        aviation.supplier_follow_up_body('sr-clarify');
    -- A total for the whole quantity becomes a unit price; an unaccepted condition stays flagged.
    ASSERT aviation.record_supplier_reply_reading('sr-open2', 't-sr-open2', 'supplier@example.test', quote || '{"price":"9000"}', NULL)
        = 'quote_needs_review';
    ASSERT aviation.record_supplier_reply_reading('sr-total', 't-sr-total', 'supplier@example.test',
        '{"outcome":"quote","price":null,"price_basis":"total","condition":"AR","certificates":[],"note":null}', NULL)
        = 'quote_needs_review';
    SELECT q.* INTO STRICT offer FROM supplier_quotes q JOIN supplier_reply_reviews v ON v.quote_id = q.id WHERE v.gmail_id = 'sr-total';
    ASSERT offer.price = round(9000::numeric / fixture.qty, 4), offer::text;
    ASSERT offer.review_reasons = '{certificates,condition_not_accepted}', offer.review_reasons::text;

    -- 060: a question the deal answers gets a reply; an advert or an unknown question does not.
    DECLARE
        body text;
        asked constant jsonb := '{"outcome":"question","note":"asks if OH is acceptable","questions":["condition"]}';
    BEGIN
        UPDATE rfqs SET status = 'sent' WHERE id = fixture_rfq.id;
        UPDATE deals SET alternate_conditions = '{}', aircraft = NULL WHERE id = fixture.id;
        INSERT INTO email_messages SELECT 'q-' || k, 't-q-' || k, 'supplier_mail', fixture.id, true
        FROM unnest(ARRAY['ask', 'advert', 'unknown', 'plane', 'mixed', 'third', 'fourth']) k;
        PERFORM aviation.claim_supplier_replies(10);
        ASSERT aviation.record_supplier_reply_reading('q-ask', 't', 'supplier@example.test', asked, NULL) = 'needs_review';
        ASSERT aviation.record_supplier_reply_reading('q-advert', 't', 'supplier@example.test', '{"outcome":"other","questions":[]}', NULL) = 'needs_review';
        ASSERT aviation.record_supplier_reply_reading('q-unknown', 't', 'supplier@example.test', asked || '{"questions":["other","bank"]}', NULL) = 'needs_review';
        ASSERT aviation.record_supplier_reply_reading('q-plane', 't', 'supplier@example.test', asked || '{"questions":["aircraft"]}', NULL) = 'needs_review';
        ASSERT aviation.record_supplier_reply_reading('q-mixed', 't', 'supplier@example.test', asked || '{"questions":["quantity","other"]}', NULL) = 'needs_review';
        ASSERT (SELECT array_agg(f.gmail_id ORDER BY f.gmail_id) FROM aviation.claim_supplier_follow_ups(10) f WHERE f.gmail_id LIKE 'q-%')
            = '{q-ask,q-mixed}', 'an advert, an unknown question and an unknown aircraft go to the operator';
        body := aviation.supplier_question_body('q-ask');
        ASSERT body LIKE '%(RFQ ' || fixture_rfq.id || E').\n\nWe need condition NE. If you can also offer another condition, please quote it separately%', body;
        ASSERT body NOT LIKE '%other question%' AND body LIKE '%Please send us your price per unit%', body;
        ASSERT aviation.supplier_question_body('q-mixed') LIKE '%quantity of ' || fixture.qty || '.%separately on your other question.%';
        ASSERT aviation.record_supplier_follow_up_draft('q-ask', 'draft-q-1') IS NOT NULL;
        ASSERT (SELECT status FROM approvals WHERE gmail_draft_id = 'draft-q-1') = 'pending', 'waits while auto-send is off';
        ASSERT (SELECT action FROM audit_log WHERE deal_id = fixture.id ORDER BY id DESC LIMIT 1) = 'supplier_follow_up_drafted', 'answered in full';
        PERFORM aviation.set_agent_send_policy('{supplier_follow_up}', '{}', 'admin:1');
        ASSERT aviation.record_supplier_follow_up_draft('q-mixed', 'draft-q-2') IS NOT NULL;
        ASSERT (SELECT status FROM approvals WHERE gmail_draft_id = 'draft-q-2') = 'approved', 'sent without approval once switched on';
        ASSERT (SELECT action FROM audit_log WHERE deal_id = fixture.id ORDER BY id DESC LIMIT 1) = 'supplier_reply_needs_review', 'the rest stays with the operator';
        ASSERT aviation.record_supplier_reply_reading('q-third', 't', 'supplier@example.test', asked, NULL) = 'needs_review';
        ASSERT EXISTS (SELECT FROM aviation.claim_supplier_follow_ups(10) f WHERE f.gmail_id = 'q-third');
        ASSERT aviation.record_supplier_follow_up_draft('q-third', 'draft-q-3') IS NOT NULL;
        ASSERT aviation.record_supplier_reply_reading('q-fourth', 't', 'supplier@example.test', asked, NULL) = 'needs_review';
        ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_follow_ups(10) f WHERE f.gmail_id = 'q-fourth'), 'three answers per RFQ';
    END;

    -- 078: a price the reader could not verify leaves the earlier offer alone and goes to the operator (deal 16).
    INSERT INTO email_messages VALUES ('sr-unread', 't-sr-unread', 'supplier_mail', fixture.id, true);
    PERFORM aviation.claim_supplier_replies(10);
    SELECT * INTO STRICT offer FROM supplier_quotes WHERE rfq_id = fixture_rfq.id ORDER BY id DESC LIMIT 1;
    ASSERT aviation.record_supplier_reply_reading('sr-unread', 't-sr-unread', 'supplier@example.test',
        '{"outcome":"quote","price":null,"price_unread":"28,5k","condition":"OH","valid_days":30}', NULL) = 'needs_review';
    ASSERT (SELECT q = offer FROM supplier_quotes q WHERE q.rfq_id = fixture_rfq.id ORDER BY q.id DESC LIMIT 1), 'the offer is unchanged';
    ASSERT (SELECT note FROM supplier_reply_reviews WHERE gmail_id = 'sr-unread') = 'price not recorded, the supplier wrote "28,5k"';

    -- A decline closes the RFQ the same way the panel's "Seller declined" does; bad numbers are never cast.
    UPDATE rfqs SET status = 'sent' WHERE id = fixture_rfq.id;
    INSERT INTO email_messages VALUES ('sr-decline', 't-sr-decline', 'supplier_mail', fixture.id, true),
        ('sr-junk', 't-sr-junk', 'supplier_mail', fixture.id, true);
    PERFORM aviation.claim_supplier_replies(10);
    ASSERT aviation.record_supplier_reply_reading('sr-junk', 't-sr-junk', 'supplier@example.test',
        quote || '{"lead_time_days":"soon","moq":"-1","quantity_available":"two"}', NULL) = 'quote_needs_review';
    ASSERT aviation.record_supplier_reply_reading('sr-decline', 't-sr-decline', 'supplier@example.test',
        '{"outcome":"declined","decline":"no_stock"}', NULL) = 'declined';
    ASSERT (SELECT status FROM rfqs WHERE id = fixture_rfq.id) = 'out_of_stock';
END
$$;

ROLLBACK;
\echo 'Supplier reply reader verified.'
