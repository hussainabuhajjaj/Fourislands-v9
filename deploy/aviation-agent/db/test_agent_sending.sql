BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture_deal bigint;
    failed bigint;
    fixture_rfq bigint;
    routine bigint;
    priced bigint;
    claimed bigint[];
BEGIN
    SELECT id INTO STRICT fixture_deal FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';

    -- Only routine types may auto-send, and the allowlist must be addresses or @domains.
    ASSERT aviation.set_agent_send_policy('{customer_quote}', '{}', 'admin:1') IS NULL, 'prices never auto-send';
    ASSERT aviation.set_agent_send_policy('{supplier_follow_up,supplier_chase}', '{}', 'admin:1'), 'the RFQ cycle may auto-send';
    ASSERT aviation.set_agent_send_policy('{}', '{not-an-address}', 'admin:1') IS NULL;
    ASSERT aviation.set_agent_send_policy('{intake_acknowledgement,supplier_rfq}', '{@Example.com,me@fourislands.net}', 'admin:1');
    ASSERT (SELECT recipient_allowlist FROM aviation.agent_control()) = '{@example.com,me@fourislands.net}';

    ASSERT aviation.send_recipients_allowed('{buyer@example.com}');
    ASSERT aviation.send_recipients_allowed('{ME@fourislands.net,buyer@example.com}');
    ASSERT NOT aviation.send_recipients_allowed('{buyer@example.com,real@customer.test}'), 'every recipient must be allowed';
    ASSERT NOT aviation.send_recipients_allowed('{buyer@notexample.com}'), 'domain match is exact';
    ASSERT NOT aviation.send_recipients_allowed('{}');

    -- Routine messages auto-approve; priced messages wait for the operator.
    INSERT INTO approvals(deal_id, message_type, gmail_draft_id) VALUES (fixture_deal, 'intake_acknowledgement', 'send-routine')
        RETURNING id INTO routine;
    INSERT INTO approvals(deal_id, message_type, gmail_draft_id) VALUES (fixture_deal, 'customer_quote', 'send-priced')
        RETURNING id INTO priced;
    ASSERT (SELECT status = 'approved' AND decided_by = 'agent:auto' FROM approvals WHERE id = routine);
    ASSERT (SELECT status FROM approvals WHERE id = priced) = 'pending';

    -- A new RFQ draft joins the queue once.
    SELECT id INTO STRICT fixture_rfq FROM rfqs WHERE deal_id = fixture_deal LIMIT 1;
    UPDATE rfqs SET gmail_draft_id = NULL WHERE id = fixture_rfq;
    UPDATE rfqs SET gmail_draft_id = 'send-rfq' WHERE id = fixture_rfq;
    ASSERT (SELECT status FROM approvals WHERE gmail_draft_id = 'send-rfq') = 'approved';

    -- Nothing is claimed outside send mode.
    ASSERT aviation.set_agent_control('draft', NULL, 'admin:1') = 'draft';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_approved_sends(10));
    ASSERT aviation.set_agent_control('send', NULL, 'admin:1') = 'send';
    SELECT array_agg(id ORDER BY id) INTO claimed FROM aviation.claim_approved_sends(10);
    ASSERT routine = ANY (claimed) AND NOT priced = ANY (claimed), 'only approved messages are claimed';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_approved_sends(10)), 'a fresh claim is not handed out twice';

    ASSERT aviation.record_approval_send(routine, 'msg-1', 'both') IS NULL, 'sent or failed, not both';
    ASSERT aviation.record_approval_send(routine, 'msg-1', NULL) = routine;
    ASSERT aviation.record_approval_send(routine, 'msg-2', NULL) IS NULL, 'a send is recorded once';
    ASSERT (SELECT gmail_message_id FROM approvals WHERE id = routine) = 'msg-1';
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'message_sent' AND output->>'approval_id' = routine::text);

    ASSERT aviation.record_approval_send((SELECT id FROM approvals WHERE gmail_draft_id = 'send-rfq'), NULL, 'recipient not allowlisted') IS NOT NULL;
    UPDATE approvals SET send_claimed_at = now() - interval '1 hour' WHERE gmail_draft_id = 'send-rfq';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_approved_sends(10)), 'failed sends are not retried';
    -- 055: the operator sees the failure and its reason.
    UPDATE approvals SET status = 'rejected', decided_at = now(), decided_by = 'admin:1' WHERE deal_id = fixture_deal AND status = 'pending';
    ASSERT (SELECT next_step FROM aviation.panel_agent_board() WHERE id = fixture_deal) = 'You: an email could not be sent; the timeline says why';
    ASSERT EXISTS (SELECT FROM aviation.panel_deal_timeline(fixture_deal, 'exceptions', 0) WHERE reference LIKE '% · recipient not allowlisted');
    -- 056: the operator retries it; the sender claims it again.
    failed := (SELECT id FROM approvals WHERE gmail_draft_id = 'send-rfq');
    ASSERT (SELECT array_agg(id) FROM aviation.panel_failed_sends(fixture_deal)) = ARRAY[failed];
    ASSERT aviation.retry_failed_send(failed, 'agent:x') IS NULL, 'admins only';
    ASSERT aviation.retry_failed_send(routine, 'admin:1') IS NULL, 'only failed sends';
    ASSERT aviation.retry_failed_send(failed, 'admin:1') = failed;
    ASSERT aviation.retry_failed_send(failed, 'admin:1') IS NULL, 'retried once';
    ASSERT NOT EXISTS (SELECT FROM aviation.panel_failed_sends(fixture_deal));
    ASSERT (SELECT array_agg(id) FROM aviation.claim_approved_sends(10)) = ARRAY[failed], 'claimed again';
    ASSERT aviation.record_approval_send(failed, NULL, 'recipient not allowlisted') = failed, 'can fail again';
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'message_send_retried' AND input->>'approval_id' = failed::text);
    -- 057: a newer RFQ to another supplier does not hide this failed one.
    INSERT INTO approvals (deal_id, message_type, gmail_draft_id) VALUES (fixture_deal, 'supplier_rfq', 'other-supplier-rfq');
    ASSERT (SELECT array_agg(id) FROM aviation.panel_failed_sends(fixture_deal)) = ARRAY[failed], 'each RFQ stands alone';
    DELETE FROM approvals WHERE gmail_draft_id = 'other-supplier-rfq';

    -- A sent RFQ email marks the RFQ sent, so follow-ups and quote intake can use it.
    UPDATE rfqs SET gmail_draft_id = NULL, status = 'draft', sent_at = NULL WHERE id = fixture_rfq;
    UPDATE rfqs SET gmail_draft_id = 'send-rfq-2' WHERE id = fixture_rfq;
    ASSERT (SELECT array_agg(id) FROM aviation.claim_approved_sends(10))
        = ARRAY[(SELECT id FROM approvals WHERE gmail_draft_id = 'send-rfq-2')];
    ASSERT aviation.record_approval_send((SELECT id FROM approvals WHERE gmail_draft_id = 'send-rfq-2'), 'msg-rfq', NULL) IS NOT NULL;
    ASSERT (SELECT status = 'sent' AND sent_at IS NOT NULL FROM rfqs WHERE id = fixture_rfq), 'RFQ marked sent';
    ASSERT EXISTS (SELECT FROM audit_log WHERE action = 'supplier_rfq_sent' AND input->>'rfq_id' = fixture_rfq::text);
    ASSERT (SELECT next_step FROM aviation.panel_agent_board() WHERE id = fixture_deal) IS DISTINCT FROM 'You: an email could not be sent; the timeline says why', 'a later send clears it';
END
$$;

ROLLBACK;
\echo 'Agent sending verified.'
