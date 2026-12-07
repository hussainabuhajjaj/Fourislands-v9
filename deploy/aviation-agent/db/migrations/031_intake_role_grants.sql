-- The n8n agents log in as aviation_intake (created on the server, outside these migrations). Migrations 024-030
-- granted their functions only to the sourcing and quote roles, so every gated agent failed with
-- "permission denied". All of these are SECURITY DEFINER; the grant is all the role needs.
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_intake') THEN
        GRANT USAGE ON SCHEMA aviation TO aviation_intake;
        GRANT EXECUTE ON FUNCTION
            aviation.agent_control(),
            aviation.send_recipients_allowed(text[]),
            aviation.claim_approved_sends(integer),
            aviation.record_approval_send(bigint, text, text),
            aviation.link_mailbox_message(text, text, text, text),
            aviation.claim_buyer_replies(integer),
            aviation.record_buyer_reply(text, text, text, text)
        TO aviation_intake;
    END IF;
END
$$;
