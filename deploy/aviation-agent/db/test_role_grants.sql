BEGIN;
-- The agents' login role exists only on the server; create it here and re-apply the grants.
CREATE ROLE aviation_intake NOLOGIN;
\i migrations/031_intake_role_grants.sql
DO $$
DECLARE fn text;
BEGIN
    FOREACH fn IN ARRAY ARRAY['aviation.agent_control()', 'aviation.send_recipients_allowed(text[])',
        'aviation.claim_approved_sends(integer)', 'aviation.record_approval_send(bigint,text,text)',
        'aviation.link_mailbox_message(text,text,text,text)', 'aviation.claim_buyer_replies(integer)',
        'aviation.record_buyer_reply(text,text,text,text)'] LOOP
        ASSERT has_function_privilege('aviation_intake', fn, 'execute'), 'aviation_intake cannot run ' || fn;
    END LOOP;
    ASSERT NOT has_function_privilege('aviation_intake', 'aviation.set_agent_control(text,text,text)', 'execute'),
        'agents must not change their own mode';
    ASSERT NOT has_function_privilege('aviation_intake', 'aviation.retry_failed_send(bigint,text)', 'execute'),
        'only the operator retries a failed send';
END
$$;
-- 067: the website's role prices offers without any table rights of its own.
CREATE ROLE aviation_quote NOLOGIN;
GRANT USAGE ON SCHEMA aviation TO aviation_quote;
GRANT EXECUTE ON FUNCTION aviation.quote_margin_input(bigint, bigint, text, integer, bigint) TO aviation_quote;
SET ROLE aviation_quote;
DO $$ BEGIN ASSERT aviation.quote_margin_input(0, 0, 'USD', 2) IS NULL; END $$;
RESET ROLE;
ROLLBACK;
\echo 'Agent role grants verified.'
