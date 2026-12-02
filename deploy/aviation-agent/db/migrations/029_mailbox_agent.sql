-- Mailbox agent: mailbox profile settings, and deterministic matching of inbox mail to running deals.
-- The Gmail account itself is an OAuth credential in n8n; no password is stored here.
ALTER TABLE aviation.agent_controls
    ADD COLUMN mailbox_address text CHECK (mailbox_address ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND length(mailbox_address) <= 254),
    ADD COLUMN sender_name text CHECK (length(sender_name) BETWEEN 1 AND 120),
    ADD COLUMN signature text CHECK (length(signature) <= 2000);

DROP FUNCTION aviation.agent_control();
CREATE FUNCTION aviation.agent_control()
RETURNS TABLE (mode text, reviewer_email text, changed_by text, changed_at timestamptz,
    auto_send_types text[], recipient_allowlist text[], mailbox_address text, sender_name text, signature text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    -- shortcut: a missing row reads as paused so agents fail closed.
    SELECT coalesce(c.mode, 'paused'), c.reviewer_email, c.changed_by, c.changed_at,
        coalesce(c.auto_send_types, '{}'), coalesce(c.recipient_allowlist, '{}'),
        c.mailbox_address, c.sender_name, c.signature
    FROM (SELECT 1) one LEFT JOIN agent_controls c ON c.id = 1;
$$;

CREATE FUNCTION aviation.set_agent_mailbox(new_address text, new_sender_name text, new_signature text, actor text)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE previous agent_controls%ROWTYPE;
BEGIN
    IF actor IS NULL OR actor !~ '^admin:[1-9][0-9]*$' THEN RETURN NULL; END IF;
    new_address := lower(nullif(btrim(new_address), ''));
    new_sender_name := nullif(btrim(new_sender_name), '');
    new_signature := nullif(btrim(new_signature), '');
    IF (new_address IS NOT NULL AND (new_address !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(new_address) > 254))
       OR length(new_sender_name) > 120 OR length(new_signature) > 2000 THEN RETURN NULL; END IF;
    SELECT * INTO previous FROM agent_controls WHERE id = 1 FOR UPDATE;
    UPDATE agent_controls SET mailbox_address = new_address, sender_name = new_sender_name,
        signature = new_signature, changed_by = actor, changed_at = now() WHERE id = 1;
    INSERT INTO audit_log(actor, action, input, output)
    VALUES (actor, 'agent_mailbox_changed',
        jsonb_build_object('mailbox_address', previous.mailbox_address, 'sender_name', previous.sender_name),
        jsonb_build_object('mailbox_address', new_address, 'sender_name', new_sender_name));
    RETURN true;
END
$$;

-- Links one inbox message to a running deal: same Gmail thread first, then the sender's open deals,
-- narrowed by a part number in the subject. Ambiguous or quote-stage buyer mail is flagged for the operator.
CREATE FUNCTION aviation.link_mailbox_message(message_id text, thread text, sender text, subject text)
RETURNS TABLE (deal_id bigint, kind text, needs_review boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    found_deal bigint;
    found_kind text := 'other';
    flagged boolean := false;
    candidates bigint[];
BEGIN
    IF message_id IS NULL OR message_id !~ '^[A-Za-z0-9_-]{1,128}$' OR thread IS NULL OR thread !~ '^[A-Za-z0-9_-]{1,128}$' THEN
        RETURN;
    END IF;
    sender := lower(btrim(coalesce(sender, '')));
    subject := upper(coalesce(subject, ''));

    SELECT d.id INTO found_deal FROM deals d
    WHERE d.status NOT IN ('delivered', 'lost', 'cancelled')
      AND (d.gmail_thread_id = thread OR d.id IN (SELECT m.deal_id FROM email_messages m WHERE m.thread_id = thread))
    ORDER BY d.id DESC LIMIT 1;

    IF found_deal IS NULL THEN
        SELECT array_agg(DISTINCT d.id) INTO candidates FROM deals d
        LEFT JOIN rfqs r ON r.deal_id = d.id
        JOIN contacts c ON c.id = d.buyer_id OR c.id = r.supplier_id
        WHERE c.email = sender AND d.status NOT IN ('delivered', 'lost', 'cancelled');
        IF cardinality(candidates) > 1 THEN
            -- Narrow by a part number or alias written in the subject; hyphens and spaces are ignored.
            SELECT array_agg(d.id) INTO candidates FROM deals d JOIN parts p ON p.id = d.part_id
            WHERE d.id = ANY (candidates)
              AND EXISTS (SELECT FROM unnest(p.part_number || p.aliases) pn
                          WHERE length(pn) >= 4 AND position(pn IN regexp_replace(subject, '[[:space:]-]', '', 'g')) > 0);
        END IF;
        IF cardinality(candidates) = 1 THEN
            found_deal := candidates[1];
        ELSIF EXISTS (SELECT FROM contacts WHERE email = sender) THEN
            flagged := true;  -- a known party whose open deal cannot be told apart
        END IF;
    END IF;

    IF found_deal IS NOT NULL THEN
        SELECT CASE WHEN c.email = sender THEN 'buyer'
                    WHEN EXISTS (SELECT FROM rfqs r JOIN contacts s ON s.id = r.supplier_id
                                 WHERE r.deal_id = d.id AND s.email = sender) THEN 'supplier'
                    ELSE 'other' END,
               d.status = 'quoted' AND c.email = sender
        INTO found_kind, flagged
        FROM deals d JOIN contacts c ON c.id = d.buyer_id WHERE d.id = found_deal;
    ELSIF EXISTS (SELECT FROM contacts WHERE email = sender AND type = 'buyer') THEN
        found_kind := 'buyer';
    ELSIF EXISTS (SELECT FROM contacts WHERE email = sender AND type = 'supplier') THEN
        found_kind := 'supplier';
    END IF;

    -- Records the link once; mail already recorded by intake or supplier replies keeps its record.
    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed)
    VALUES (message_id, thread, found_kind || '_mail', found_deal, true)
    ON CONFLICT (gmail_id) DO NOTHING;
    IF FOUND AND (found_deal IS NOT NULL OR flagged) THEN
        INSERT INTO audit_log (deal_id, actor, action, input, output)
        VALUES (found_deal, 'agent:mailbox', CASE WHEN flagged THEN 'mail_needs_review' ELSE 'mail_linked' END,
            jsonb_build_object('gmail_id', message_id, 'thread_id', thread),
            jsonb_build_object('kind', found_kind));
    END IF;
    RETURN QUERY SELECT found_deal, found_kind, flagged;
END
$$;

REVOKE ALL ON FUNCTION aviation.agent_control(), aviation.set_agent_mailbox(text, text, text, text),
    aviation.link_mailbox_message(text, text, text, text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.agent_control(), aviation.set_agent_mailbox(text, text, text, text) TO aviation_quote;
    END IF;
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_sourcing') THEN
        GRANT EXECUTE ON FUNCTION aviation.agent_control(), aviation.link_mailbox_message(text, text, text, text) TO aviation_sourcing;
    END IF;
END
$$;
