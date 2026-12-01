BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    control record;
    audits bigint;
BEGIN
    SELECT * INTO STRICT control FROM aviation.agent_control();
    ASSERT control.mode = 'paused', 'agents must start paused';

    SELECT count(*) INTO audits FROM audit_log WHERE action = 'agent_control_changed';
    ASSERT aviation.set_agent_control('shadow', ' reviewer@example.test ', 'admin:1') = 'shadow';
    SELECT * INTO STRICT control FROM aviation.agent_control();
    ASSERT control.mode = 'shadow' AND control.reviewer_email = 'reviewer@example.test' AND control.changed_by = 'admin:1';
    ASSERT (SELECT count(*) FROM audit_log WHERE action = 'agent_control_changed') = audits + 1;

    ASSERT aviation.set_agent_control('send', NULL, 'admin:1') IS NULL, 'unknown mode rejected';
    ASSERT aviation.set_agent_control('draft', 'not-an-email', 'admin:1') IS NULL, 'bad reviewer email rejected';
    ASSERT aviation.set_agent_control('draft', NULL, 'n8n') IS NULL, 'only panel admins change controls';
    ASSERT aviation.set_agent_control('paused', '', 'admin:2') = 'paused';
    SELECT * INTO STRICT control FROM aviation.agent_control();
    ASSERT control.mode = 'paused' AND control.reviewer_email IS NULL;

    DELETE FROM agent_controls;
    ASSERT (SELECT mode FROM aviation.agent_control()) = 'paused', 'missing row fails closed';
END
$$;

ROLLBACK;
\echo 'Agent controls verified.'
