BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture_deal bigint;
    pending bigint;
    board record;
BEGIN
    SELECT id INTO STRICT fixture_deal FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    UPDATE deals SET status = 'sourcing' WHERE id = fixture_deal;
    INSERT INTO audit_log(deal_id, actor, action) VALUES (fixture_deal, 'agent:intake', 'deal_created');
    INSERT INTO approvals(deal_id, message_type, gmail_draft_id)
    VALUES (fixture_deal, 'intake_acknowledgement', 'fixture-board-draft') RETURNING id INTO pending;

    SELECT * INTO STRICT board FROM aviation.panel_agent_board() WHERE id = fixture_deal;
    ASSERT board.status = 'sourcing' AND board.last_action = 'deal_created' AND board.last_actor = 'agent:intake';
    ASSERT board.pending_approvals = 1;
    ASSERT EXISTS (SELECT FROM aviation.panel_pending_approvals() WHERE id = pending AND deal_id = fixture_deal);

    ASSERT aviation.decide_panel_approval(pending, 'send', 'admin:1') IS NULL, 'unknown decision rejected';
    ASSERT aviation.decide_panel_approval(pending, 'approved', 'agent:intake') IS NULL, 'only panel admins decide';
    ASSERT aviation.decide_panel_approval(pending, 'approved', 'admin:1') = pending;
    ASSERT aviation.decide_panel_approval(pending, 'rejected', 'admin:1') IS NULL, 'a decision is final';
    ASSERT NOT EXISTS (SELECT FROM aviation.panel_pending_approvals() WHERE id = pending);
    SELECT * INTO STRICT board FROM aviation.panel_agent_board() WHERE id = fixture_deal;
    ASSERT board.last_action = 'approval_approved' AND board.last_actor = 'admin:1' AND board.pending_approvals = 0;

    UPDATE deals SET status = 'cancelled' WHERE id = fixture_deal;
    ASSERT NOT EXISTS (SELECT FROM aviation.panel_agent_board() WHERE id = fixture_deal), 'finished deals leave the board';
END
$$;

ROLLBACK;
\echo 'Agent board verified.'
