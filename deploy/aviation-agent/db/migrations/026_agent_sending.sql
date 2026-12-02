-- Real sending: one queue (approvals) and one sender. Routine types may auto-approve; prices never do.
ALTER TABLE aviation.agent_controls DROP CONSTRAINT agent_controls_mode_check;
ALTER TABLE aviation.agent_controls
    ADD CONSTRAINT agent_controls_mode_check CHECK (mode IN ('paused', 'shadow', 'draft', 'send')),
    ADD COLUMN auto_send_types text[] NOT NULL DEFAULT '{}'
        CHECK (auto_send_types <@ ARRAY['intake_acknowledgement', 'supplier_rfq']::text[]),
    ADD COLUMN recipient_allowlist text[] NOT NULL DEFAULT '{}';

ALTER TABLE aviation.approvals
    ADD COLUMN send_claimed_at timestamptz,
    ADD COLUMN sent_at timestamptz,
    ADD COLUMN gmail_message_id text,
    ADD COLUMN send_error text;

DROP FUNCTION aviation.agent_control();
CREATE FUNCTION aviation.agent_control()
RETURNS TABLE (mode text, reviewer_email text, changed_by text, changed_at timestamptz,
    auto_send_types text[], recipient_allowlist text[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    -- shortcut: a missing row reads as paused so agents fail closed.
    SELECT coalesce(c.mode, 'paused'), c.reviewer_email, c.changed_by, c.changed_at,
        coalesce(c.auto_send_types, '{}'), coalesce(c.recipient_allowlist, '{}')
    FROM (SELECT 1) one LEFT JOIN agent_controls c ON c.id = 1;
$$;

CREATE OR REPLACE FUNCTION aviation.set_agent_control(new_mode text, new_reviewer_email text, actor text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE previous agent_controls%ROWTYPE;
BEGIN
    IF actor IS NULL OR actor !~ '^admin:[1-9][0-9]*$' OR new_mode NOT IN ('paused', 'shadow', 'draft', 'send') THEN RETURN NULL; END IF;
    new_reviewer_email := nullif(btrim(new_reviewer_email), '');
    IF new_reviewer_email IS NOT NULL AND (new_reviewer_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(new_reviewer_email) > 254) THEN
        RETURN NULL;
    END IF;
    SELECT * INTO previous FROM agent_controls WHERE id = 1 FOR UPDATE;
    UPDATE agent_controls SET mode = new_mode, reviewer_email = new_reviewer_email, changed_by = actor, changed_at = now()
    WHERE id = 1;
    INSERT INTO audit_log(actor, action, input, output)
    VALUES (actor, 'agent_control_changed',
        jsonb_build_object('mode', previous.mode, 'reviewer_email', previous.reviewer_email),
        jsonb_build_object('mode', new_mode, 'reviewer_email', new_reviewer_email));
    RETURN new_mode;
END
$$;

CREATE FUNCTION aviation.set_agent_send_policy(new_auto_types text[], new_allowlist text[], actor text)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE entry text;
BEGIN
    IF actor IS NULL OR actor !~ '^admin:[1-9][0-9]*$' OR new_auto_types IS NULL OR new_allowlist IS NULL
       OR NOT new_auto_types <@ ARRAY['intake_acknowledgement', 'supplier_rfq']::text[] THEN RETURN NULL; END IF;
    FOREACH entry IN ARRAY new_allowlist LOOP
        -- An entry is a full address or '@domain'.
        IF lower(entry) !~ '^([^@\s]+)?@[a-z0-9.-]+\.[a-z]{2,}$' THEN RETURN NULL; END IF;
    END LOOP;
    UPDATE agent_controls SET auto_send_types = new_auto_types,
        recipient_allowlist = ARRAY(SELECT DISTINCT lower(x) FROM unnest(new_allowlist) x ORDER BY 1),
        changed_by = actor, changed_at = now()
    WHERE id = 1;
    INSERT INTO audit_log(actor, action, output)
    VALUES (actor, 'agent_send_policy_changed', jsonb_build_object('auto_send_types', new_auto_types, 'recipient_allowlist', new_allowlist));
    RETURN true;
END
$$;

-- Every address must match the allowlist; an empty allowlist allows everyone (the live setting).
CREATE FUNCTION aviation.send_recipients_allowed(addresses text[])
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT cardinality(addresses) > 0 AND (
        cardinality(c.recipient_allowlist) = 0 OR NOT EXISTS (
            SELECT FROM unnest(addresses) a
            WHERE NOT EXISTS (SELECT FROM unnest(c.recipient_allowlist) e
                WHERE lower(a) = e OR (left(e, 1) = '@' AND lower(a) LIKE '%' || e))))
    FROM aviation.agent_control() c;
$$;

CREATE FUNCTION aviation.auto_approve_routine_message()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE auto_types text[] := (SELECT c.auto_send_types FROM aviation.agent_control() c);
BEGIN
    IF NEW.status = 'pending' AND NEW.message_type = ANY (auto_types) THEN
        NEW.status := 'approved'; NEW.decided_at := now(); NEW.decided_by := 'agent:auto';
    END IF;
    RETURN NEW;
END
$$;
CREATE TRIGGER approvals_auto_approve BEFORE INSERT ON aviation.approvals
    FOR EACH ROW EXECUTE FUNCTION aviation.auto_approve_routine_message();

CREATE FUNCTION aviation.queue_supplier_rfq_draft()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
BEGIN
    INSERT INTO approvals (deal_id, message_type, gmail_draft_id)
    VALUES (NEW.deal_id, 'supplier_rfq', NEW.gmail_draft_id) ON CONFLICT (gmail_draft_id) DO NOTHING;
    RETURN NEW;
END
$$;
CREATE TRIGGER rfqs_queue_draft AFTER UPDATE OF gmail_draft_id ON aviation.rfqs
    FOR EACH ROW WHEN (OLD.gmail_draft_id IS NULL AND NEW.gmail_draft_id IS NOT NULL)
    EXECUTE FUNCTION aviation.queue_supplier_rfq_draft();

-- Claims approved, unsent messages only in send mode. A stale claim is retried; Gmail rejects a draft that was already sent.
CREATE FUNCTION aviation.claim_approved_sends(batch integer)
RETURNS TABLE (id bigint, gmail_draft_id text)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    UPDATE approvals a SET send_claimed_at = now()
    WHERE a.id IN (
        SELECT x.id FROM approvals x
        WHERE (SELECT mode FROM aviation.agent_control()) = 'send'
          AND x.status = 'approved' AND x.sent_at IS NULL AND x.send_error IS NULL
          AND (x.send_claimed_at IS NULL OR x.send_claimed_at < now() - interval '15 minutes')
        ORDER BY x.decided_at, x.id LIMIT least(greatest(batch, 1), 20) FOR UPDATE SKIP LOCKED)
    RETURNING a.id, a.gmail_draft_id;
$$;

CREATE FUNCTION aviation.record_approval_send(target_approval bigint, message_id text, failure text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE recorded approvals%ROWTYPE;
BEGIN
    IF (message_id IS NULL) = (failure IS NULL)
       OR (message_id IS NOT NULL AND message_id !~ '^[A-Za-z0-9_-]{1,128}$') THEN RETURN NULL; END IF;
    UPDATE approvals SET sent_at = CASE WHEN message_id IS NULL THEN NULL ELSE now() END,
        gmail_message_id = message_id, send_error = left(failure, 300)
    WHERE id = target_approval AND send_claimed_at IS NOT NULL AND sent_at IS NULL AND send_error IS NULL
    RETURNING * INTO recorded;
    IF NOT FOUND THEN RETURN NULL; END IF;
    INSERT INTO audit_log(deal_id, actor, action, output)
    VALUES (recorded.deal_id, 'agent:sender', CASE WHEN message_id IS NULL THEN 'message_send_failed' ELSE 'message_sent' END,
        jsonb_build_object('approval_id', recorded.id, 'message_type', recorded.message_type,
            'gmail_message_id', message_id, 'error', left(failure, 300)));
    RETURN recorded.id;
END
$$;

REVOKE ALL ON FUNCTION aviation.agent_control(), aviation.set_agent_send_policy(text[], text[], text),
    aviation.send_recipients_allowed(text[]), aviation.auto_approve_routine_message(),
    aviation.queue_supplier_rfq_draft(), aviation.claim_approved_sends(integer),
    aviation.record_approval_send(bigint, text, text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.agent_control(), aviation.set_agent_send_policy(text[], text[], text) TO aviation_quote;
    END IF;
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_sourcing') THEN
        GRANT EXECUTE ON FUNCTION aviation.agent_control() TO aviation_sourcing;
    END IF;
END
$$;
