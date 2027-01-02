-- The agent handles the whole RFQ cycle (decided 12 December 2026): supplier follow-ups (039) and no-reply chases (044)
-- may auto-send like RFQs. The operator turns each on in the panel; the recipient allowlist still applies.
ALTER TABLE aviation.agent_controls DROP CONSTRAINT agent_controls_auto_send_types_check,
    ADD CONSTRAINT agent_controls_auto_send_types_check CHECK (auto_send_types <@
        ARRAY['intake_acknowledgement', 'supplier_rfq', 'supplier_follow_up', 'supplier_chase']::text[]);

DO $migration$
DECLARE
    old constant text := 'ARRAY[''intake_acknowledgement'', ''supplier_rfq'']::text[]';
    def text := pg_get_functiondef('aviation.set_agent_send_policy(text[],text[],text)'::regprocedure);
BEGIN
    IF array_length(string_to_array(def, old), 1) <> 2 THEN
        RAISE EXCEPTION '051: set_agent_send_policy does not contain the type list exactly once';
    END IF;
    EXECUTE replace(def, old,
        'ARRAY[''intake_acknowledgement'', ''supplier_rfq'', ''supplier_follow_up'', ''supplier_chase'']::text[]');
END
$migration$;
