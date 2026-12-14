-- The operator may retry an email the sender agent could not send (e.g. the recipient was added to the allowlist
-- afterwards). Retrying clears the failure, so the sender claims the approval again and re-checks the recipients;
-- the Gmail draft was kept on failure. Only the latest approval of its kind on an open deal can be retried.
CREATE FUNCTION aviation.panel_failed_sends(target_deal bigint)
RETURNS TABLE (id bigint, label text, error text, failed_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT a.id,
        CASE WHEN a.message_type = 'supplier_rfq' AND c.company IS NOT NULL THEN 'Supplier RFQ · ' || c.company
             ELSE initcap(replace(a.message_type, '_', ' ')) END,
        a.send_error, a.send_claimed_at
    FROM approvals a
    JOIN deals d ON d.id = a.deal_id AND d.status NOT IN ('delivered', 'lost', 'cancelled')
    LEFT JOIN rfqs r ON r.gmail_draft_id = a.gmail_draft_id
    LEFT JOIN contacts c ON c.id = r.supplier_id
    WHERE a.deal_id = target_deal AND a.send_error IS NOT NULL
      AND NOT EXISTS (SELECT FROM approvals g WHERE g.deal_id = a.deal_id AND g.message_type = a.message_type AND g.id > a.id)
    ORDER BY a.id;
$$;

CREATE FUNCTION aviation.retry_failed_send(target_approval bigint, actor text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE retried approvals%ROWTYPE;
BEGIN
    IF actor IS NULL OR actor !~ '^admin:[1-9][0-9]*$' THEN RETURN NULL; END IF;
    UPDATE approvals a SET send_error = NULL, send_claimed_at = NULL
    WHERE a.id = target_approval
      AND a.id IN (SELECT f.id FROM aviation.panel_failed_sends(a.deal_id) f)
    RETURNING a.* INTO retried;
    IF NOT FOUND THEN RETURN NULL; END IF;
    INSERT INTO audit_log (deal_id, actor, action, input)
    VALUES (retried.deal_id, actor, 'message_send_retried',
        jsonb_build_object('approval_id', retried.id, 'message_type', retried.message_type));
    RETURN retried.id;
END
$$;

REVOKE ALL ON FUNCTION aviation.panel_failed_sends(bigint), aviation.retry_failed_send(bigint, text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_failed_sends(bigint), aviation.retry_failed_send(bigint, text) TO aviation_quote;
    END IF;
END
$$;
