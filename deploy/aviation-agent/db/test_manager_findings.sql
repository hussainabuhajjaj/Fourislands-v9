-- 073: "no answer" needs a reminder that left, a company is asked once per deal, and the report counts what the board shows.
BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    rfq bigint;
    other bigint;
    chase bigint;
    found_search bigint;
    step text;
    waiting bigint;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT id INTO STRICT rfq FROM rfqs WHERE deal_id = fixture.id;
    UPDATE deals SET status = 'sourcing', condition = 'NE' WHERE id = fixture.id;
    UPDATE deals SET status = 'rfq_sent' WHERE id = fixture.id;
    DELETE FROM approvals WHERE deal_id = fixture.id;
    DELETE FROM supplier_quotes WHERE rfq_id = rfq;
    PERFORM aviation.set_agent_control('send', NULL, 'admin:1');
    UPDATE rfqs SET status = 'sent', sent_at = now() - interval '9 days', follow_up_count = 2, last_follow_up_at = now() - interval '4 days' WHERE id = rfq;
    INSERT INTO approvals (deal_id, message_type, gmail_draft_id, status, decided_at, decided_by, send_claimed_at, send_error)
    VALUES (fixture.id, 'supplier_chase', 'mf-chase', 'approved', now(), 'agent:auto', now(), 'recipient not allowlisted') RETURNING id INTO chase;
    INSERT INTO audit_log (deal_id, actor, action, input, output) VALUES (fixture.id, 'agent:supplier-replies', 'supplier_chase_drafted',
        jsonb_build_object('rfq_id', rfq), jsonb_build_object('approval_id', chase));

    -- The reminder failed: nobody was silent. It stays visible after a reminder to another supplier.
    ASSERT aviation.record_unanswered_rfqs() = 0, 'the reminder never left';
    INSERT INTO approvals (deal_id, message_type, gmail_draft_id, status, decided_at, decided_by)
    VALUES (fixture.id, 'supplier_chase', 'mf-other', 'approved', now(), 'agent:auto') RETURNING id INTO other;
    INSERT INTO audit_log (deal_id, actor, action, input, output) VALUES (fixture.id, 'agent:supplier-replies', 'supplier_chase_drafted',
        jsonb_build_object('rfq_id', 0), jsonb_build_object('approval_id', other));
    ASSERT EXISTS (SELECT FROM aviation.panel_failed_sends(fixture.id) f WHERE f.id = chase), 'the failed reminder is shown';
    DELETE FROM approvals WHERE id = other;

    -- The old, wrong record no longer counts once the reminder is sent; three quiet days later it is recorded again.
    INSERT INTO audit_log (deal_id, actor, action, input, occurred_at) VALUES (fixture.id, 'agent:supplier-replies', 'supplier_no_answer',
        jsonb_build_object('rfq_id', rfq), now() - interval '1 day');
    ASSERT aviation.rfq_unanswered(rfq);
    ASSERT aviation.retry_failed_send(chase, 'admin:1') = chase;
    UPDATE approvals SET send_claimed_at = now() WHERE id = chase;
    ASSERT aviation.record_approval_send(chase, 'mf-sent', NULL) = chase;
    ASSERT (SELECT last_follow_up_at FROM rfqs WHERE id = rfq) = now(), 'the wait starts when the reminder leaves';
    ASSERT NOT aviation.rfq_unanswered(rfq);
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step IS NULL OR step NOT LIKE '%no supplier left%', step;
    ASSERT aviation.record_unanswered_rfqs() = 0, 'three days first';
    UPDATE rfqs SET last_follow_up_at = now() - interval '3 days' WHERE id = rfq;
    DELETE FROM audit_log WHERE deal_id = fixture.id AND action = 'supplier_no_answer';
    ASSERT aviation.record_unanswered_rfqs() = 1;
    ASSERT aviation.record_unanswered_rfqs() = 0, 'recorded once';

    -- One company, one request: the same name or domain under another address is not a new supplier.
    INSERT INTO contacts (company, email, type) VALUES ('AeroBase Group', 'sales@aerobase.test', 'supplier') RETURNING id INTO other;
    INSERT INTO rfqs (deal_id, supplier_id) VALUES (fixture.id, other);
    INSERT INTO supplier_searches (deal_id, requested_by, status, claimed_at) VALUES (fixture.id, 'admin:1', 'claimed', now()) RETURNING id INTO found_search;
    ASSERT aviation.record_supplier_suggestion(found_search, 'AeroBase', 'info@aerobase.test', 'https://aerobase.test/p') IS NULL, 'same domain';
    ASSERT aviation.record_supplier_suggestion(found_search, 'Aerobase Group.', 'info@other.test', 'https://other.test/p') IS NULL, 'same name';
    INSERT INTO contacts (company, email, type) VALUES ('Relay One', 'one@app.partsrfq.com', 'supplier') RETURNING id INTO other;
    INSERT INTO rfqs (deal_id, supplier_id) VALUES (fixture.id, other);
    ASSERT aviation.record_supplier_suggestion(found_search, 'Relay Two', 'two@app.partsrfq.com', 'https://relay.test/p') IS NOT NULL, 'a relay serves many sellers';

    -- The report counts a flagged deal without a draft.
    waiting := (aviation.agent_report('day')->'agents'->>'pending_approvals')::bigint;
    INSERT INTO audit_log (deal_id, actor, action, occurred_at) VALUES (fixture.id, 'agent:supplier-replies', 'supplier_reply_needs_review', now() + interval '1 second');
    SELECT b.next_step INTO step FROM aviation.panel_agent_board() b WHERE b.id = fixture.id;
    ASSERT step LIKE 'You: check the flagged%', step;
    ASSERT (aviation.agent_report('day')->'agents'->>'pending_approvals')::bigint = waiting + 1;
END
$$;

ROLLBACK;
\echo 'Manager findings verified.'
