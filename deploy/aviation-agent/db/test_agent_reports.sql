BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture record;
    report jsonb;
    claimed record;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    ASSERT fixture.created_at IS NOT NULL OR NOT EXISTS (SELECT FROM audit_log WHERE deal_id = fixture.id),
        'created_at backfilled from the audit log';

    -- Status changes are audited, so the report can count them.
    UPDATE deals SET status = 'needs_review', created_at = now() - interval '2 hours' WHERE id = fixture.id;
    UPDATE deals SET status = 'sourcing' WHERE id = fixture.id;
    ASSERT EXISTS (SELECT FROM audit_log WHERE deal_id = fixture.id AND action = 'deal_status_changed'
        AND output->>'to' = 'sourcing'), 'status change audited';
    INSERT INTO approvals (deal_id, message_type, gmail_draft_id) VALUES (fixture.id, 'supplier_follow_up', 'report-draft');
    INSERT INTO audit_log (deal_id, actor, action, output)
    VALUES (fixture.id, 'agent:supplier-replies', 'supplier_reply_needs_review', '{"note": "asked for the aircraft"}');
    PERFORM aviation.record_agent_error('Aviation Intake', 'Get Message', 'Gmail returned 401', '77');

    report := aviation.agent_report('day', now() + interval '1 second');  -- rows written now() sit on the open upper bound
    ASSERT report->>'period' = 'day';
    ASSERT report->'deals'->'new' @> jsonb_build_array(jsonb_build_object('id', fixture.id)), 'new deal listed';
    ASSERT (report->'deals'->'status_changes'->>'sourcing')::int >= 1;
    ASSERT (report->'agents'->'drafts_made'->>'supplier_follow_up')::int = 1, 'drafts counted';
    ASSERT (report->'agents'->>'pending_approvals')::int >= 1;
    ASSERT report->'agents'->'problems' @> '[{"action": "supplier_reply_needs_review", "note": "asked for the aircraft"}]';
    ASSERT report->'agents'->'problems' @> '[{"action": "workflow_error", "actor": "n8n:Aviation Intake", "note": "Get Message: Gmail returned 401"}]';
    ASSERT aviation.agent_report('day', now() - interval '3 days')->'deals'->'new' = '[]', 'outside the window';
    ASSERT aviation.agent_report('year') IS NULL, 'unknown period';
    ASSERT (aviation.agent_report('month', now() + interval '1 second')->'agents'->>'problem_count')::int >= 2;

    -- Emails: nothing while paused or without an address; then one per finished period, retried only when stale.
    UPDATE agent_controls SET mode = 'paused', reviewer_email = NULL, mailbox_address = NULL WHERE id = 1;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_agent_reports());
    UPDATE agent_controls SET mode = 'draft', reviewer_email = 'operator@example.test' WHERE id = 1;
    ASSERT (SELECT count(*) FROM aviation.claim_agent_reports()) = 3, 'day, week and month';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_agent_reports()), 'claimed once';
    SELECT * INTO STRICT claimed FROM agent_reports WHERE period = 'day';
    ASSERT claimed.recipient = 'operator@example.test' AND claimed.period_end = date_trunc('day', now() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC';
    ASSERT aviation.record_agent_report('day', claimed.period_end, NULL, 'gmail 500');
    UPDATE agent_reports SET claimed_at = now() - interval '1 hour' WHERE period = 'day';
    ASSERT (SELECT period FROM aviation.claim_agent_reports()) = 'day', 'failed send retried';
    ASSERT aviation.record_agent_report('day', claimed.period_end, 'gmail-1', NULL);
    ASSERT aviation.record_agent_report('day', claimed.period_end, 'gmail-2', NULL) IS NULL, 'recorded once';
    UPDATE agent_reports SET claimed_at = now() - interval '1 hour';
    ASSERT (SELECT count(*) FROM aviation.claim_agent_reports()) = 2, 'sent report not resent';
END
$$;

ROLLBACK;
\echo 'Agent reports verified.'
