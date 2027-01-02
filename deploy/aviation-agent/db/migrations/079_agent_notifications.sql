-- The operator is emailed what is new (decided 29 December 2026): deals the agents add, mail from buyers and suppliers and
-- how it was read, search results, emails the agents send, quotes, orders and failures. At most one email per check
-- (5 minutes), to the reviewer address of the reports (042). The operator's own actions are not repeated to them.
-- One row: everything up to notified_until was emailed; a claimed window without a sent email is taken again, together
-- with what came later, so a Gmail outage delays news but loses none.
CREATE TABLE aviation.agent_notifications (
    id integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    notified_until timestamptz NOT NULL DEFAULT now(),
    claimed_until timestamptz,
    claimed_at timestamptz,
    failure text CHECK (length(failure) <= 300)
);
INSERT INTO aviation.agent_notifications DEFAULT VALUES;

CREATE FUNCTION aviation.agent_news(since timestamptz, upto timestamptz)
RETURNS TABLE (at timestamptz, deal_id bigint, part text, buyer text, label text, detail text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH news AS (
        SELECT d.created_at AS at, d.id AS deal_id, 'New deal' AS label,
            d.qty || ' x ' || d.condition || ', from ' || d.source AS detail, 0 AS entry
        FROM deals d WHERE d.created_at >= since AND d.created_at < upto
          AND NOT EXISTS (SELECT FROM audit_log a WHERE a.deal_id = d.id AND a.action = 'marketplace_deal_created')
        UNION ALL
        SELECT l.occurred_at, l.deal_id,
            CASE WHEN l.action IN ('mail_linked', 'mail_needs_review')
                THEN 'New email from the ' || CASE WHEN l.output->>'kind' IN ('buyer', 'supplier') THEN l.output->>'kind' ELSE 'other side' END
                ELSE k.label END,
            concat_ws(' · ',
                CASE WHEN l.action = 'message_sent' THEN replace(l.output->>'message_type', '_', ' ') END,
                CASE WHEN l.action LIKE 'supplier_search%' THEN (l.output->>'found') || ' found' END,
                CASE WHEN l.action = 'buyer_condition_answered' THEN
                    (l.output->>'answer') || ' to ' || array_to_string(ARRAY(SELECT jsonb_array_elements_text(l.output->'asked')), ', ') END,
                CASE WHEN l.action = 'buyer_quote_failed' THEN l.output->>'result' END,
                (SELECT concat_ws(' ', s.company || ':', q.currency, q.price, q.condition) FROM supplier_quotes q
                    JOIN rfqs r ON r.id = q.rfq_id JOIN contacts s ON s.id = r.supplier_id
                    WHERE l.action LIKE 'supplier_reply%' AND q.id = CASE WHEN l.output->>'quote_id' ~ '^\d{1,18}$' THEN (l.output->>'quote_id')::bigint END),
                CASE WHEN l.action LIKE 'supplier_reply%' AND l.output->>'quote_id' IS NULL THEN l.input->>'sender' END,
                aviation.review_note(l.output)),
            l.id
        FROM audit_log l JOIN (VALUES
            ('mail_linked', ''), ('mail_needs_review', ''),
            ('supplier_reply_recorded', 'Supplier reply read'), ('supplier_reply_needs_review', 'Supplier reply needs a check'),
            ('supplier_no_answer', 'Supplier did not answer'),
            ('buyer_condition_answered', 'Buyer answered our condition question'), ('buyer_reply_proposed', 'Buyer reply read, price proposed'),
            ('buyer_reply_needs_review', 'Buyer reply needs a check'), ('buyer_order_needs_review', 'Buyer order needs a check'),
            ('buyer_po_verified', 'Buyer order recorded'),
            ('supplier_search_done', 'Supplier search finished'), ('supplier_search_needs_review', 'Supplier search finished'),
            ('buyer_quote_drafted', 'Buyer quote prepared'), ('buyer_quote_failed', 'Buyer quote failed'),
            ('supplier_order_drafted', 'Supplier order prepared'),
            ('message_sent', 'Email sent'), ('message_send_failed', 'Email could not be sent'),
            ('deal_closed_lost', 'Deal closed as lost')) k(action, label) ON k.action = l.action
        WHERE l.occurred_at >= since AND l.occurred_at < upto AND l.actor NOT LIKE 'admin:%'
    )
    SELECT n.at, n.deal_id, coalesce(p.aliases[1], p.part_number), c.company, n.label, left(n.detail, 400)
    FROM news n LEFT JOIN deals d ON d.id = n.deal_id LEFT JOIN parts p ON p.id = d.part_id LEFT JOIN contacts c ON c.id = d.buyer_id
    ORDER BY n.at, n.entry;
$$;

CREATE FUNCTION aviation.claim_agent_notifications()
RETURNS TABLE (recipient text, total bigint, items jsonb)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    control agent_controls%ROWTYPE;
    news_window agent_notifications%ROWTYPE;
    to_address text;
BEGIN
    SELECT * INTO control FROM agent_controls WHERE id = 1;
    to_address := coalesce(control.reviewer_email, control.mailbox_address);
    IF NOT FOUND OR control.mode = 'paused' OR to_address IS NULL THEN RETURN; END IF;
    -- shortcut: rows are stamped when their transaction starts, so the last minute waits for the next check; raise it if
    -- an agent transaction ever takes longer.
    UPDATE agent_notifications SET claimed_until = now() - interval '1 minute', claimed_at = now()
    WHERE id = 1 AND notified_until < now() - interval '1 minute' AND (claimed_at IS NULL OR claimed_at < now() - interval '10 minutes')
    RETURNING * INTO news_window;
    IF NOT FOUND THEN RETURN; END IF;
    RETURN QUERY
    WITH news AS (SELECT row_number() OVER () AS n, x.* FROM aviation.agent_news(news_window.notified_until, news_window.claimed_until) x)
    SELECT to_address, count(*), jsonb_agg(to_jsonb(news) - 'n' ORDER BY news.n) FILTER (WHERE news.n <= 100)
    FROM news HAVING count(*) > 0;
    IF NOT FOUND THEN
        UPDATE agent_notifications SET notified_until = claimed_until, claimed_until = NULL, claimed_at = NULL WHERE id = 1;
    END IF;
END
$$;

CREATE FUNCTION aviation.record_agent_notification(message_id text, error text)
RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    UPDATE agent_notifications SET
        notified_until = CASE WHEN message_id IS NULL THEN notified_until ELSE claimed_until END,
        claimed_until = CASE WHEN message_id IS NULL THEN claimed_until END,
        claimed_at = CASE WHEN message_id IS NULL THEN claimed_at END,
        failure = left(CASE WHEN message_id IS NULL THEN coalesce(error, 'no message id') END, 300)
    WHERE id = 1 AND claimed_until IS NOT NULL
    RETURNING true;
$$;

REVOKE ALL ON aviation.agent_notifications FROM PUBLIC;
REVOKE ALL ON FUNCTION aviation.agent_news(timestamptz, timestamptz), aviation.claim_agent_notifications(),
    aviation.record_agent_notification(text, text) FROM PUBLIC;
DO $$
DECLARE role_name text;
BEGIN
    FOREACH role_name IN ARRAY ARRAY['aviation_sourcing', 'aviation_intake'] LOOP
        IF EXISTS (SELECT FROM pg_roles WHERE rolname = role_name) THEN
            EXECUTE format('GRANT EXECUTE ON FUNCTION aviation.claim_agent_notifications(),
                aviation.record_agent_notification(text, text) TO %I', role_name);
        END IF;
    END LOOP;
END
$$;
