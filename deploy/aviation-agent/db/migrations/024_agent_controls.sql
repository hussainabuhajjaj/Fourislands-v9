-- Single operator control for every agent: paused (kill switch), shadow (read and record only), draft (unsent drafts allowed).
CREATE TABLE aviation.agent_controls (
    id smallint PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    mode text NOT NULL DEFAULT 'paused' CHECK (mode IN ('paused', 'shadow', 'draft')),
    reviewer_email text CHECK (reviewer_email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND length(reviewer_email) <= 254),
    changed_by text NOT NULL DEFAULT 'migration:024',
    changed_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO aviation.agent_controls DEFAULT VALUES;

CREATE FUNCTION aviation.agent_control()
RETURNS TABLE (mode text, reviewer_email text, changed_by text, changed_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    -- shortcut: a missing row reads as paused so agents fail closed.
    SELECT coalesce(c.mode, 'paused'), c.reviewer_email, c.changed_by, c.changed_at
    FROM (SELECT 1) one LEFT JOIN agent_controls c ON c.id = 1;
$$;

CREATE FUNCTION aviation.set_agent_control(new_mode text, new_reviewer_email text, actor text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE previous agent_controls%ROWTYPE;
BEGIN
    IF actor IS NULL OR actor !~ '^admin:[1-9][0-9]*$' OR new_mode NOT IN ('paused', 'shadow', 'draft') THEN RETURN NULL; END IF;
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

REVOKE ALL ON aviation.agent_controls FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION aviation.agent_control(), aviation.set_agent_control(text, text, text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.agent_control(), aviation.set_agent_control(text, text, text) TO aviation_quote;
    END IF;
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_sourcing') THEN
        GRANT EXECUTE ON FUNCTION aviation.agent_control() TO aviation_sourcing;
    END IF;
END
$$;
