-- 083: a supplier that leaves our questions about its offer open for 3 days is reminded once.
BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    rfq bigint;
    offer bigint;
    reminder text;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT id INTO STRICT rfq FROM rfqs WHERE deal_id = fixture.id;
    UPDATE deals SET status = 'sourcing', condition = 'AR', alternate_conditions = '{}' WHERE id = fixture.id;
    UPDATE deals SET status = 'rfq_sent' WHERE id = fixture.id;
    DELETE FROM approvals WHERE deal_id = fixture.id;
    UPDATE rfqs SET status = 'sent', sent_at = now() - interval '5 days' WHERE id = rfq;
    PERFORM aviation.set_agent_control('draft', NULL, 'admin:1');
    PERFORM aviation.set_agent_send_policy('{supplier_follow_up}', '{}', 'admin:1');

    -- Asked once, sent; not reminded before 3 days.
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed) VALUES ('or-1', 't-or', 'supplier_mail', fixture.id, true);
    PERFORM aviation.claim_supplier_replies(10);
    ASSERT aviation.record_supplier_reply_reading('or-1', 't-or', 'supplier@example.test',
        '{"outcome":"quote","price":"12100","currency":"USD","price_basis":null,"condition":"AR","certificates":[]}', NULL) = 'quote_needs_review';
    SELECT f.body INTO reminder FROM aviation.claim_supplier_follow_ups(10) f WHERE f.gmail_id = 'or-1';
    ASSERT reminder LIKE '%Thank you for your quote%', reminder;
    ASSERT aviation.record_supplier_follow_up_draft('or-1', 'or-d1') IS NOT NULL;
    SELECT quote_id INTO STRICT offer FROM supplier_reply_reviews WHERE gmail_id = 'or-1';
    UPDATE supplier_reply_reviews SET claimed_at = now() - interval '4 days', reviewed_at = now() - interval '4 days',
        follow_up_claimed_at = now() - interval '4 days' WHERE gmail_id = 'or-1';
    ASSERT NOT aviation.follow_up_reminder_due('or-1'), 'never sent';
    UPDATE approvals SET sent_at = now() - interval '2 days' WHERE gmail_draft_id = 'or-d1';
    ASSERT NOT aviation.follow_up_reminder_due('or-1'), 'two days';
    UPDATE approvals SET sent_at = now() - interval '3 days' WHERE gmail_draft_id = 'or-d1';
    ASSERT aviation.follow_up_reminder_due('or-1'), 'three days';

    -- No reminder: expired offer, possible repair, only the condition open, or a condition the buyer refused.
    UPDATE supplier_quotes SET valid_until = now() WHERE id = offer;
    ASSERT NOT aviation.follow_up_reminder_due('or-1'), 'expired';
    UPDATE supplier_quotes SET valid_until = NULL, supplier_note = 'May be a repair or exchange offer, not a sale: check the email.' WHERE id = offer;
    ASSERT NOT aviation.follow_up_reminder_due('or-1'), 'repair or exchange';
    UPDATE supplier_quotes SET supplier_note = NULL, condition = 'OH', review_reasons = '{condition_not_accepted}' WHERE id = offer;
    ASSERT NOT aviation.follow_up_reminder_due('or-1'), 'nothing to complete';
    UPDATE supplier_quotes SET review_reasons = '{price_basis,condition_not_accepted}' WHERE id = offer;
    ASSERT aviation.follow_up_reminder_due('or-1'), 'buyer not asked yet';
    INSERT INTO buyer_condition_questions (deal_id, conditions, reminder, gmail_draft_id, asked_at, answer, answered_at)
    VALUES (fixture.id, '{OH}', false, 'or-q', now(), 'no', now());
    ASSERT NOT aviation.follow_up_reminder_due('or-1'), 'refused condition';
    UPDATE supplier_quotes SET condition = 'AR', review_reasons = '{price_basis,certificates}' WHERE id = offer;

    -- A newer mail holds it, even unread; mail from someone else does not.
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed) VALUES ('or-2', 't-or', 'supplier_mail', fixture.id, true);
    ASSERT NOT aviation.follow_up_reminder_due('or-1'), 'unread mail';
    INSERT INTO supplier_reply_reviews (gmail_id, deal_id, rfq_id, outcome) VALUES ('or-2', fixture.id, rfq, 'needs_review');
    ASSERT NOT aviation.follow_up_reminder_due('or-1'), 'newer reply';
    UPDATE supplier_reply_reviews SET rfq_id = NULL, outcome = 'not_eligible' WHERE gmail_id = 'or-2';

    -- Paused agents and closed RFQs send nothing.
    PERFORM aviation.set_agent_control('paused', NULL, 'admin:1');
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_follow_ups(10)), 'paused';
    PERFORM aviation.set_agent_control('draft', NULL, 'admin:1');
    UPDATE rfqs SET status = 'no_bid' WHERE id = rfq;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_follow_ups(10)), 'closed RFQ';
    UPDATE rfqs SET status = 'sent' WHERE id = rfq;

    -- One reminder, with the open questions, and never a second.
    SELECT f.body INTO reminder FROM aviation.claim_supplier_follow_ups(10) f WHERE f.gmail_id = 'or-1';
    ASSERT reminder LIKE '%This is a short reminder about your quote for part number%please confirm:%12100%certificates%', reminder;
    ASSERT reminder NOT LIKE '%Thank you for your quote%';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_follow_ups(10)), 'claimed once';
    ASSERT aviation.record_supplier_follow_up_draft('or-1', 'or-d2') IS NOT NULL;
    ASSERT (SELECT (message_type, status) FROM approvals WHERE gmail_draft_id = 'or-d2') = ('supplier_follow_up'::text, 'approved'::text);
    UPDATE approvals SET sent_at = now() - interval '9 days' WHERE gmail_draft_id = 'or-d2';
    UPDATE supplier_reply_reviews SET follow_up_claimed_at = now() - interval '9 days' WHERE gmail_id = 'or-1';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_follow_ups(10)), 'second reminder';
    ASSERT aviation.record_supplier_follow_up_draft('or-1', 'or-d3') IS NULL, 'second reminder draft';
END
$$;

ROLLBACK;
\echo 'Incomplete offer reminder verified.'
