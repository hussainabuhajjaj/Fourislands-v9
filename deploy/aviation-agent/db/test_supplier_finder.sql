BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    fixture_rfq rfqs%ROWTYPE;
    found_search record;
    listing bigint;
    manual bigint;
    unseen bigint;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT * INTO STRICT fixture_rfq FROM rfqs WHERE deal_id = fixture.id;
    UPDATE deals SET condition = 'NE', status = 'sourcing' WHERE id = fixture.id;
    UPDATE rfqs SET status = 'sent', sent_at = now() - interval '1 day' WHERE id = fixture_rfq.id;
    UPDATE deals SET status = 'rfq_sent' WHERE id = fixture.id;

    -- Nothing runs while agents are paused; a seller who may still answer is not given up on.
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_searches(5, 3));
    ASSERT aviation.set_agent_control('draft', NULL, 'admin:1') = 'draft';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_searches(5, 3)), 'the RFQ is one day old';

    -- Once every seller has declined, one search is queued and claimed.
    ASSERT aviation.record_panel_rfq_decline(fixture.id, fixture_rfq.id, 'sold', 'admin:1') IS NULL;
    ASSERT aviation.record_panel_rfq_decline(fixture.id, fixture_rfq.id, 'out_of_stock', 'agent:x') IS NULL;
    ASSERT aviation.record_panel_rfq_decline(fixture.id, fixture_rfq.id, 'out_of_stock', 'admin:1') = fixture_rfq.id;
    ASSERT aviation.record_panel_rfq_decline(fixture.id, fixture_rfq.id, 'no_bid', 'admin:1') IS NULL, 'recorded once';
    SELECT * INTO STRICT found_search FROM aviation.claim_supplier_searches(5, 3);
    ASSERT found_search.deal_id = fixture.id AND found_search.part_number = 'FIXTURE-001'
        AND found_search.condition = 'NE' AND found_search.quantity = 2;
    ASSERT found_search.known_emails @> ARRAY['buyer@example.test', 'supplier@example.test'];
    ASSERT found_search.model = 'small', 'searches start on the small model (048)';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_searches(5, 3)), 'one automatic search per deal';

    -- Known parties and malformed input are refused; a new supplier becomes an unconfirmed suggestion.
    ASSERT aviation.record_supplier_suggestion(found_search.search_id, 'Fixture Supplier', 'supplier@example.test', 'https://example.test/p') IS NULL;
    ASSERT aviation.record_supplier_suggestion(found_search.search_id, 'Buyer', 'BUYER@example.test', 'https://example.test/p') IS NULL;
    ASSERT aviation.record_supplier_suggestion(found_search.search_id, 'Parts Co', 'sales@parts.test', 'http://parts.test/p') IS NULL;
    ASSERT aviation.record_supplier_suggestion(found_search.search_id, NULL, NULL, NULL) IS NULL;
    ASSERT aviation.record_supplier_suggestion(found_search.search_id, 'Parts Co', 'not-an-email', 'https://parts.test/p') IS NULL;
    listing := aviation.record_supplier_suggestion(found_search.search_id, ' Parts Co ', 'Sales@Parts.test', 'https://parts.test/p/FIXTURE-001');
    ASSERT listing IS NOT NULL;
    ASSERT aviation.record_supplier_suggestion(found_search.search_id, 'Parts Co', 'sales@parts.test', 'https://parts.test/x') IS NULL, 'listed once';
    ASSERT (SELECT status FROM deals WHERE id = fixture.id) = 'rfq_sent', 'new suppliers keep the deal in rfq_sent (041)';
    ASSERT (SELECT quantity IS NULL AND quantity_covers AND part_matches AND condition_matches AND rfq_id IS NOT NULL
                AND found_by = 'agent:supplier_finder' AND source_url = 'https://parts.test/p/FIXTURE-001' AND email = 'sales@parts.test'
            FROM aviation.panel_supplier_listings(fixture.id) WHERE id = listing);
    -- A listing page that refused us still gets an RFQ, and the record says the listing was not seen (065).
    unseen := aviation.record_supplier_suggestion(found_search.search_id, 'Blocked Co', 'sales@blocked.test', 'https://market.test/p', false);
    ASSERT (SELECT input->>'reason' FROM audit_log WHERE action = 'supplier_listing_approved' AND (input->>'listing_id')::bigint = unseen)
        = 'listing page refused us; the email is on the company website';
    ASSERT (SELECT NOT (input->>'listing_seen')::boolean FROM audit_log WHERE action = 'supplier_suggested' AND (output->>'listing_id')::bigint = unseen);
    DELETE FROM rfqs WHERE deal_id = fixture.id AND supplier_id = (SELECT id FROM contacts WHERE email = 'sales@blocked.test');
    ASSERT aviation.finish_supplier_search(found_search.search_id, NULL, 'web search returned 2; 1 sent to page check') = 'done';
    ASSERT (SELECT note FROM supplier_searches WHERE id = found_search.search_id) = 'web search returned 2; 1 sent to page check';
    ASSERT aviation.finish_supplier_search(found_search.search_id, NULL) IS NULL, 'finished once';
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'supplier_search_done' AND (output->>'found')::int = 2);
    ASSERT aviation.record_supplier_suggestion(found_search.search_id, 'Late Co', 'late@late.test', 'https://late.test/p') IS NULL,
        'a finished search adds nothing';

    -- The page check passed and the deal was reviewed, so the agent approved it (052); approving again changes nothing.
    ASSERT EXISTS (SELECT FROM audit_log WHERE deal_id = fixture.id AND action = 'supplier_listing_approved'
                   AND actor = 'agent:supplier_finder' AND (input->>'listing_id')::bigint = listing);
    ASSERT aviation.approve_deal_supplier_listing(fixture.id, listing, 'admin:1') IS NOT NULL;
    ASSERT (SELECT status FROM deals WHERE id = fixture.id) = 'rfq_sent', 'approving keeps rfq_sent (041)';
    ASSERT (SELECT approved_supplier_ids FROM aviation.approved_rfqs_awaiting_draft(5) WHERE deal_id = fixture.id)
        = ARRAY[(SELECT id FROM contacts WHERE email = 'sales@parts.test' AND type = 'supplier')], 'RFQ agent drafts it';
    ASSERT (SELECT (input->>'listing_seen')::boolean FROM audit_log WHERE action = 'supplier_suggested' AND (output->>'listing_id')::bigint = listing);
    ASSERT aviation.record_deal_supplier_listing(fixture.id, 'Manual Co', 'manual@manual.test', 'FIXTURE001', 'NE', 1) IS NOT NULL,
        'operator adds a supplier after RFQs were sent (041)';

    -- A requested search runs again; a failed one is flagged for the operator.
    ASSERT aviation.request_supplier_search(fixture.id, 'agent:supplier_finder') IS NULL, 'only admins request';
    manual := aviation.request_supplier_search(fixture.id, 'admin:1');
    ASSERT manual IS NOT NULL AND aviation.request_supplier_search(fixture.id, 'admin:1') = manual, 'one open search per deal';
    ASSERT (SELECT search_id FROM aviation.claim_supplier_searches(5, 3)) = manual;
    -- Nothing found on the small model: the same search is queued once more for the large model (048).
    ASSERT aviation.finish_supplier_search(manual, NULL, 'web search returned 0; 0 sent to page check') = 'retry';
    ASSERT (SELECT (status, model, note) FROM supplier_searches WHERE id = manual)
        = ('queued'::text, 'large'::text, 'small model: web search returned 0; 0 sent to page check'::text);
    ASSERT (SELECT (search_id, model) FROM aviation.claim_supplier_searches(5, 3)) = (manual, 'large'::text);
    ASSERT aviation.finish_supplier_search(manual, 'web search failed', 'ignored when the search failed') = 'failed';
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'supplier_search_needs_review' AND output->>'note' = 'web search failed');
    ASSERT (SELECT status FROM aviation.panel_supplier_search(fixture.id)) = 'failed';

    -- 064. A manual search no longer ends automatic sourcing: 3 days after the last one the agent searches again, five times at most (071).
    UPDATE rfqs SET status = 'no_bid', sent_at = now() - interval '9 days' WHERE deal_id = fixture.id;
    ASSERT (SELECT next_step FROM aviation.panel_agent_board() WHERE id = fixture.id) LIKE 'Agent: no supplier left to wait for%',
        'an empty search is not a flagged message';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_searches(5, 3)), 'searched today';
    UPDATE supplier_searches SET finished_at = now() - interval '4 days' WHERE deal_id = fixture.id;
    SELECT * INTO STRICT found_search FROM aviation.claim_supplier_searches(5, 3);
    ASSERT found_search.deal_id = fixture.id AND found_search.search_id > manual, 'searched again';
    ASSERT (SELECT next_step FROM aviation.panel_agent_board() WHERE id = fixture.id) = 'Agent: searching for suppliers';
    UPDATE supplier_searches SET status = 'done', finished_at = now() - interval '4 days' WHERE id = found_search.search_id;
    INSERT INTO supplier_searches (deal_id, requested_by, status, finished_at)
    SELECT fixture.id, 'agent:supplier_finder', 'done', now() - interval '4 days' FROM generate_series(1, 5 - (SELECT count(*)::integer
        FROM supplier_searches WHERE deal_id = fixture.id AND requested_by = 'agent:supplier_finder'));
    ASSERT aviation.next_supplier_search(fixture.id, 3) IS NULL, 'at most 5 agent searches';
    ASSERT (SELECT next_step FROM aviation.panel_agent_board() WHERE id = fixture.id) LIKE 'You: no supplier left to wait for%';

    -- A deal with no supplier at all is searched again only after a search that found nobody.
    INSERT INTO deals (buyer_id, part_id, qty, condition, certs_required, source, source_request_id, status)
    SELECT buyer_id, part_id, qty, 'NE', certs_required, 'fixture', 'search-again', 'needs_review' FROM deals WHERE id = fixture.id
    RETURNING id INTO listing;
    ASSERT aviation.next_supplier_search(listing, 3) IS NULL, 'the operator has not asked for a search';
    INSERT INTO supplier_searches (deal_id, requested_by, status, finished_at) VALUES (listing, 'admin:1', 'done', now() - interval '1 day');
    ASSERT aviation.next_supplier_search(listing, 3) = now() + interval '2 days';
    ASSERT (SELECT next_step FROM aviation.panel_agent_board() WHERE id = listing) LIKE 'Agent: found no supplier; searching again on%';

    -- An operator listing still needs a stated quantity.
    BEGIN
        INSERT INTO deal_supplier_listings (deal_id, supplier_id, part_number, condition, quantity)
        SELECT fixture.id, id, 'FIXTURE001', 'NE', NULL FROM contacts WHERE email = 'supplier@example.test';
        RAISE EXCEPTION 'listing without quantity accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END
$$;

ROLLBACK;
\echo 'Supplier finder verified.'
