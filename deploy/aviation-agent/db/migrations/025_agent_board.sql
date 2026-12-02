-- Agent activity board: where every deal is, the last recorded action, and the decisions waiting for the operator.
CREATE FUNCTION aviation.panel_agent_board()
RETURNS TABLE (id bigint, part_number text, buyer_company text, status text,
    last_action text, last_actor text, last_at timestamptz, pending_approvals bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT d.id, coalesce(p.aliases[1], p.part_number), c.company, d.status::text,
        a.action, a.actor, a.occurred_at,
        (SELECT count(*) FROM approvals x WHERE x.deal_id = d.id AND x.status = 'pending')
    FROM deals d JOIN contacts c ON c.id = d.buyer_id JOIN parts p ON p.id = d.part_id
    LEFT JOIN LATERAL (
        SELECT l.action, l.actor, l.occurred_at FROM audit_log l
        WHERE l.deal_id = d.id ORDER BY l.occurred_at DESC, l.id DESC LIMIT 1
    ) a ON true
    WHERE d.status NOT IN ('delivered', 'lost', 'cancelled')
    ORDER BY a.occurred_at DESC NULLS LAST, d.id DESC LIMIT 200;
$$;

CREATE FUNCTION aviation.panel_pending_approvals()
RETURNS TABLE (id bigint, deal_id bigint, part_number text, message_type text, gmail_draft_id text, requested_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT a.id, a.deal_id, coalesce(p.aliases[1], p.part_number), a.message_type, a.gmail_draft_id, a.requested_at
    FROM approvals a JOIN deals d ON d.id = a.deal_id JOIN parts p ON p.id = d.part_id
    WHERE a.status = 'pending'
    ORDER BY a.requested_at, a.id LIMIT 200;
$$;

CREATE FUNCTION aviation.decide_panel_approval(target_approval bigint, decision text, reviewer text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE decided approvals%ROWTYPE;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$' OR decision NOT IN ('approved', 'rejected') THEN RETURN NULL; END IF;
    UPDATE approvals SET status = decision, decided_at = now(), decided_by = reviewer
    WHERE id = target_approval AND status = 'pending' RETURNING * INTO decided;
    IF NOT FOUND THEN RETURN NULL; END IF;
    INSERT INTO audit_log(deal_id, actor, action, input)
    VALUES (decided.deal_id, reviewer, 'approval_' || decision,
        jsonb_build_object('approval_id', decided.id, 'message_type', decided.message_type, 'gmail_draft_id', decided.gmail_draft_id));
    RETURN decided.id;
END
$$;

REVOKE EXECUTE ON FUNCTION aviation.panel_agent_board(), aviation.panel_pending_approvals(),
    aviation.decide_panel_approval(bigint, text, text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_agent_board(), aviation.panel_pending_approvals(),
            aviation.decide_panel_approval(bigint, text, text) TO aviation_quote;
    END IF;
END
$$;
