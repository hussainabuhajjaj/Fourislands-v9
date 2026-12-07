-- Suppliers often answer an RFQ from another address at the same company (parts@ asked, dept.stores@ replies).
-- The mailbox agent now links such mail as supplier mail when the sender's company domain received an RFQ on
-- the deal, so the supplier reply reader can register it. Free-mail domains never count as a company.

CREATE FUNCTION aviation.company_domain(address text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = pg_catalog
AS $$
    SELECT CASE WHEN lower(address) ~ '^[^@[:space:]]+@[^@[:space:]]+$'
                 AND split_part(lower(address), '@', 2) NOT IN ('gmail.com', 'googlemail.com', 'outlook.com', 'hotmail.com',
                     'live.com', 'yahoo.com', 'icloud.com', 'aol.com', 'proton.me', 'protonmail.com')
           THEN split_part(lower(address), '@', 2) END
$$;

CREATE OR REPLACE FUNCTION aviation.link_mailbox_message(message_id text, thread text, sender text, subject text)
RETURNS TABLE (deal_id bigint, kind text, needs_review boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    found_deal bigint;
    found_kind text := 'other';
    flagged boolean := false;
    candidates bigint[];
    sender_company text;
BEGIN
    IF message_id IS NULL OR message_id !~ '^[A-Za-z0-9_-]{1,128}$' OR thread IS NULL OR thread !~ '^[A-Za-z0-9_-]{1,128}$' THEN
        RETURN;
    END IF;
    sender := lower(btrim(coalesce(sender, '')));
    subject := upper(coalesce(subject, ''));
    sender_company := company_domain(sender);

    SELECT d.id INTO found_deal FROM deals d
    WHERE d.status NOT IN ('delivered', 'lost', 'cancelled')
      AND (d.gmail_thread_id = thread OR d.id IN (SELECT m.deal_id FROM email_messages m WHERE m.thread_id = thread))
    ORDER BY d.id DESC LIMIT 1;

    IF found_deal IS NULL THEN
        SELECT array_agg(DISTINCT d.id) INTO candidates FROM deals d
        LEFT JOIN rfqs r ON r.deal_id = d.id
        JOIN contacts c ON c.id = d.buyer_id OR c.id = r.supplier_id
        WHERE c.email = sender AND d.status NOT IN ('delivered', 'lost', 'cancelled');
        IF candidates IS NULL AND sender_company IS NOT NULL THEN
            -- A colleague of a supplier that received an RFQ.
            SELECT array_agg(DISTINCT d.id) INTO candidates FROM deals d
            JOIN rfqs r ON r.deal_id = d.id AND r.sent_at IS NOT NULL
            JOIN contacts c ON c.id = r.supplier_id AND c.type = 'supplier'
            WHERE company_domain(c.email) = sender_company AND d.status NOT IN ('delivered', 'lost', 'cancelled');
        END IF;
        IF cardinality(candidates) > 1 THEN
            flagged := true;  -- several open deals: the operator decides unless the subject settles it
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
                                 WHERE r.deal_id = d.id AND (s.email = sender
                                     OR (r.sent_at IS NOT NULL AND s.type = 'supplier' AND company_domain(s.email) = sender_company)))
                    THEN 'supplier'
                    ELSE 'other' END,
               d.status = 'quoted' AND c.email = sender
        INTO found_kind, flagged
        FROM deals d JOIN contacts c ON c.id = d.buyer_id WHERE d.id = found_deal;
    ELSIF EXISTS (SELECT FROM contacts WHERE email = sender AND type = 'buyer') THEN
        found_kind := 'buyer';
    ELSIF EXISTS (SELECT FROM contacts WHERE email = sender AND type = 'supplier') OR flagged THEN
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

REVOKE ALL ON FUNCTION aviation.company_domain(text) FROM PUBLIC;
