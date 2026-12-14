BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    buyer text;
    supplier text;
    second_deal bigint;
    part2 bigint;
    r record;
    stage deal_status;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT email INTO STRICT buyer FROM contacts WHERE id = fixture.buyer_id;
    SELECT c.email INTO STRICT supplier FROM rfqs x JOIN contacts c ON c.id = x.supplier_id WHERE x.deal_id = fixture.id LIMIT 1;
    UPDATE deals SET status = 'sourcing', gmail_thread_id = NULL WHERE id = fixture.id;
    DELETE FROM email_messages WHERE thread_id IN ('t-buyer', 't-other', 't-deal', 't-two');

    -- Settings: admin only, valid address, stored lowercased; agent_control exposes them.
    ASSERT aviation.set_agent_mailbox('sales@fourislands.net', 'Four Islands', 'Regards', 'agent:x') IS NULL;
    ASSERT aviation.set_agent_mailbox('not-an-address', NULL, NULL, 'admin:1') IS NULL;
    ASSERT aviation.set_agent_mailbox(' Sales@FourIslands.net ', 'Four Islands Sales', 'Regards,' || chr(10) || 'Sales', 'admin:1');
    ASSERT (SELECT (mailbox_address, sender_name) = ('sales@fourislands.net', 'Four Islands Sales') FROM aviation.agent_control());

    ASSERT NOT EXISTS (SELECT FROM aviation.link_mailbox_message('bad id!', 't-x', buyer, ''));

    -- The buyer's only open deal; a repeat is recorded once.
    SELECT * INTO r FROM aviation.link_mailbox_message('m-buyer', 't-buyer', upper(buyer), 'Re: quote');
    ASSERT r.deal_id = fixture.id AND r.kind = 'buyer' AND NOT r.needs_review, r::text;
    PERFORM aviation.link_mailbox_message('m-buyer', 't-buyer', buyer, 'Re: quote');
    ASSERT (SELECT count(*) FROM audit_log WHERE action = 'mail_linked' AND input->>'gmail_id' = 'm-buyer') = 1;
    ASSERT (SELECT deal_id FROM email_messages WHERE gmail_id = 'm-buyer') = fixture.id, 'shows on the deal timeline';

    -- A supplier on the deal's RFQ; an unknown sender links nothing and logs nothing.
    SELECT * INTO r FROM aviation.link_mailbox_message('m-supplier', 't-supplier', supplier, 'Offer');
    ASSERT r.deal_id = fixture.id AND r.kind = 'supplier', r::text;
    -- 055 withdrew 054: mail from a supplier's address (an advert, say) does not mark our RFQ sent.
    ASSERT (SELECT bool_and(x.sent_at IS NULL) FROM rfqs x WHERE x.deal_id = fixture.id), 'RFQ left unsent';
    ASSERT (SELECT status FROM deals WHERE id = fixture.id) = 'sourcing';
    SELECT * INTO r FROM aviation.link_mailbox_message('m-other', 't-other', 'news@example.org', 'Weekly digest');
    ASSERT r.deal_id IS NULL AND r.kind = 'other' AND NOT r.needs_review;
    ASSERT NOT EXISTS (SELECT FROM audit_log WHERE input->>'gmail_id' = 'm-other');

    -- A colleague at the supplier's company answers a sent RFQ; free-mail domains never count.
    SELECT * INTO r FROM aviation.link_mailbox_message('m-early', 't-early', 'stores@' || split_part(supplier, '@', 2), 'Quote');
    ASSERT r.deal_id IS NULL, 'no RFQ sent yet';
    UPDATE rfqs SET sent_at = now() WHERE deal_id = fixture.id;
    SELECT * INTO r FROM aviation.link_mailbox_message('m-colleague', 't-colleague', 'Stores@' || split_part(supplier, '@', 2), 'Quote');
    ASSERT r.deal_id = fixture.id AND r.kind = 'supplier' AND NOT r.needs_review, r::text;
    ASSERT (SELECT category FROM email_messages WHERE gmail_id = 'm-colleague') = 'supplier_mail';
    -- Mail filed as other before it could be linked is linked when re-read; linked mail is never moved.
    INSERT INTO email_messages (gmail_id, thread_id, category, processed) VALUES ('m-late', 't-late', 'other_mail', true);
    SELECT * INTO r FROM aviation.link_mailbox_message('m-late', 't-late', 'stores@' || split_part(supplier, '@', 2), 'Quote');
    ASSERT (SELECT (category, deal_id) FROM email_messages WHERE gmail_id = 'm-late') = ('supplier_mail'::text, fixture.id);
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'mail_linked' AND input->>'gmail_id' = 'm-late');
    PERFORM aviation.link_mailbox_message('m-buyer', 't-buyer', 'stores@' || split_part(supplier, '@', 2), 'x');
    ASSERT (SELECT category FROM email_messages WHERE gmail_id = 'm-buyer') = 'buyer_mail';
    UPDATE contacts SET email = 'fixture.supplier@gmail.com' WHERE email = supplier;
    SELECT * INTO r FROM aviation.link_mailbox_message('m-free', 't-free', 'someone@gmail.com', 'Quote');
    ASSERT r.deal_id IS NULL AND r.kind = 'other', r::text;
    UPDATE contacts SET email = supplier WHERE email = 'fixture.supplier@gmail.com';

    -- The deal thread wins whoever writes in it.
    UPDATE deals SET gmail_thread_id = 't-deal' WHERE id = fixture.id;
    SELECT * INTO r FROM aviation.link_mailbox_message('m-thread', 't-deal', 'colleague@example.org', 'fwd');
    ASSERT r.deal_id = fixture.id AND r.kind = 'other';

    -- Two open deals for one buyer: flagged unless the subject names the part.
    INSERT INTO parts (part_number) VALUES ('MAILTEST123') RETURNING id INTO part2;
    INSERT INTO deals (buyer_id, part_id, qty, source, source_request_id, status)
    VALUES (fixture.buyer_id, part2, 1, 'fixture', 'mail-two', 'new') RETURNING id INTO second_deal;
    FOREACH stage IN ARRAY ARRAY['sourcing','rfq_sent','quotes_received','quoted']::deal_status[] LOOP
        UPDATE deals SET status = stage WHERE id = second_deal;
    END LOOP;
    SELECT * INTO r FROM aviation.link_mailbox_message('m-two', 't-two', buyer, 'Question');
    ASSERT r.deal_id IS NULL AND r.kind = 'buyer' AND r.needs_review, r::text;
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'mail_needs_review' AND input->>'gmail_id' = 'm-two');
    SELECT * INTO r FROM aviation.link_mailbox_message('m-two-pn', 't-two-pn', buyer, 'PO for MAIL-TEST 123');
    ASSERT r.deal_id = second_deal AND r.needs_review, 'buyer mail on a quoted deal goes to the operator';

    -- Gmail's receipt time is kept (049); without one the link time is used, never a future time.
    PERFORM aviation.link_mailbox_message('m-timed', 't-timed', buyer, 'x', '2026-12-01 10:00+00');
    ASSERT (SELECT received_at FROM email_messages WHERE gmail_id = 'm-timed') = '2026-12-01 10:00+00';
    PERFORM aviation.link_mailbox_message('m-future', 't-future', buyer, 'x', now() + interval '1 day');
    ASSERT (SELECT received_at <= now() FROM email_messages WHERE gmail_id = 'm-future');
    -- Supplier mail after the buyer was quoted: no reader takes it, so it goes to the operator with the subject (049).
    UPDATE deals SET gmail_thread_id = NULL WHERE id = fixture.id;
    FOREACH stage IN ARRAY ARRAY['rfq_sent','quotes_received','quoted']::deal_status[] LOOP
        UPDATE deals SET status = stage WHERE id = fixture.id;
    END LOOP;
    SELECT * INTO r FROM aviation.link_mailbox_message('m-sold', 't-sold', supplier, 'Part sold, sorry', NULL);
    ASSERT r.deal_id = fixture.id AND r.kind = 'supplier' AND r.needs_review, r::text;
    ASSERT (SELECT output->>'note' FROM audit_log WHERE action = 'mail_needs_review' AND input->>'gmail_id' = 'm-sold')
        = 'no agent acts on supplier mail at this stage: PART SOLD, SORRY';
END
$$;

ROLLBACK;
\echo 'Mailbox agent verified.'
