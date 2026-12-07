-- Agent reports (decided 7 December 2026): a day, week and month summary of deals, suppliers, money and agent work,
-- shown in the panel and emailed to the operator's reviewer address. Every figure is read from recorded data; nothing
-- is estimated. Periods are UTC: a day ends at 00:00, a week on Monday 00:00, a month on the 1st.

-- Deal creation and status changes were not recorded with a time; reports need both.
ALTER TABLE aviation.deals ADD COLUMN created_at timestamptz;
UPDATE aviation.deals d SET created_at = (SELECT min(occurred_at) FROM aviation.audit_log WHERE deal_id = d.id);
ALTER TABLE aviation.deals ALTER COLUMN created_at SET DEFAULT now();

CREATE FUNCTION aviation.audit_deal_status_change() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
BEGIN
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (NEW.id, 'system:status', 'deal_status_changed',
        jsonb_build_object('from', OLD.status), jsonb_build_object('to', NEW.status));
    RETURN NEW;
END
$$;
CREATE TRIGGER audit_deal_status_change AFTER UPDATE OF status ON aviation.deals
FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status) EXECUTE FUNCTION aviation.audit_deal_status_change();

-- Workflow failures from n8n's error workflow; agents' SQL already audits its own failures.
CREATE TABLE aviation.agent_errors (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    workflow text NOT NULL CHECK (length(workflow) BETWEEN 1 AND 200),
    node text CHECK (length(node) <= 200),
    message text NOT NULL CHECK (length(message) BETWEEN 1 AND 500),
    execution_id text CHECK (length(execution_id) <= 100),
    occurred_at timestamptz NOT NULL DEFAULT now()
);

CREATE FUNCTION aviation.record_agent_error(workflow_name text, node_name text, error_message text, execution text)
RETURNS bigint
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    INSERT INTO agent_errors (workflow, node, message, execution_id)
    VALUES (left(coalesce(nullif(btrim(workflow_name), ''), 'unknown workflow'), 200), left(node_name, 200),
        left(coalesce(nullif(btrim(error_message), ''), 'no error message'), 500), left(execution, 100))
    RETURNING id;
$$;

CREATE FUNCTION aviation.agent_report_window(period text, period_end timestamptz)
RETURNS tstzrange LANGUAGE sql IMMUTABLE STRICT SET search_path = pg_catalog
AS $$
    SELECT tstzrange(period_end - CASE period WHEN 'day' THEN interval '1 day' WHEN 'week' THEN interval '7 days'
        WHEN 'month' THEN interval '1 month' END, period_end, '[)');
$$;

CREATE FUNCTION aviation.agent_report(period text, period_end timestamptz DEFAULT now())
RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH w AS (SELECT aviation.agent_report_window(period, period_end) AS r),
    log AS (SELECT l.* FROM audit_log l, w WHERE l.occurred_at <@ w.r),
    deal_names AS (
        SELECT d.id, coalesce(p.aliases[1], p.part_number) AS part, c.company AS buyer, d.status::text AS status
        FROM deals d JOIN parts p ON p.id = d.part_id JOIN contacts c ON c.id = d.buyer_id
    ),
    sent_rfqs AS (SELECT r.* FROM rfqs r, w WHERE r.sent_at <@ w.r),
    offers AS (
        SELECT q.*, r.deal_id, s.company AS supplier
        FROM log l JOIN supplier_quotes q ON q.id = (l.output->>'quote_id')::bigint
        JOIN rfqs r ON r.id = q.rfq_id JOIN contacts s ON s.id = r.supplier_id
        WHERE l.action = 'supplier_quote_ingested'
    ),
    pos AS (
        SELECT o.deal_id, o.po_number, q.price, q.margin, q.currency
        FROM buyer_purchase_orders o JOIN customer_quotes q ON q.id = o.customer_quote_id, w WHERE o.verified_at <@ w.r
    ),
    sent_quotes AS (
        SELECT q.deal_id, q.price, q.margin, q.currency
        FROM log l JOIN customer_quotes q ON q.id = (l.input->>'quote_id')::bigint
        WHERE l.action = 'buyer_quote_send_verified'
    ),
    problems AS (
        SELECT l.occurred_at, l.deal_id, l.actor, l.action,
            left(coalesce(l.output->>'note', l.output->>'error', l.output->>'reason', l.input->>'note', ''), 200) AS note
        FROM log l WHERE l.action ~ '(fail|needs_review|error|rejected)'
        UNION ALL
        SELECT e.occurred_at, NULL, 'n8n:' || e.workflow, 'workflow_error',
            left(coalesce(e.node || ': ', '') || e.message, 200)
        FROM agent_errors e, w WHERE e.occurred_at <@ w.r
    )
    SELECT jsonb_build_object(
        'period', period,
        'from', lower(w.r), 'to', upper(w.r),
        'deals', jsonb_build_object(
            'new', (SELECT coalesce(jsonb_agg(to_jsonb(n) ORDER BY n.id), '[]') FROM deal_names n
                JOIN deals d ON d.id = n.id WHERE d.created_at <@ w.r),
            'status_changes', (SELECT coalesce(jsonb_object_agg(t, c), '{}') FROM (
                SELECT output->>'to' AS t, count(*) AS c FROM log WHERE action = 'deal_status_changed' GROUP BY 1) s),
            'won', (SELECT count(DISTINCT deal_id) FROM log WHERE action = 'deal_status_changed' AND output->>'to' = 'po_received'),
            'lost', (SELECT count(DISTINCT deal_id) FROM log WHERE action = 'deal_status_changed' AND output->>'to' IN ('lost', 'cancelled')),
            'open_by_status', (SELECT coalesce(jsonb_object_agg(status, c), '{}') FROM (
                SELECT status::text, count(*) AS c FROM deals WHERE status NOT IN ('delivered', 'lost', 'cancelled') GROUP BY 1) s),
            'stuck', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'part', n.part, 'status', n.status,
                    'last_activity', a.last_at) ORDER BY a.last_at NULLS FIRST), '[]')
                FROM deal_names n LEFT JOIN LATERAL (SELECT max(occurred_at) AS last_at FROM audit_log WHERE deal_id = n.id) a ON true
                WHERE n.status NOT IN ('delivered', 'lost', 'cancelled')
                  AND (a.last_at IS NULL OR a.last_at < upper(w.r) - interval '3 days'))
        ),
        'suppliers', jsonb_build_object(
            'rfqs_sent', (SELECT count(*) FROM sent_rfqs),
            'rfqs_answered', (SELECT count(*) FROM sent_rfqs r WHERE r.status <> 'sent'),
            'offers', (SELECT coalesce(jsonb_agg(jsonb_build_object('deal_id', o.deal_id, 'supplier', o.supplier,
                    'price', o.price, 'currency', o.currency, 'condition', o.condition, 'lead_time_days', o.lead_time_days)
                    ORDER BY o.deal_id, o.price), '[]') FROM offers o),
            'declined', (SELECT count(*) FROM log WHERE action IN ('supplier_reply', 'supplier_reply_recorded')
                AND output->>'outcome' IN ('declined', 'no_bid', 'out_of_stock')),
            'suggested', (SELECT count(*) FROM log WHERE action = 'supplier_suggested'),
            'no_reply_3_days', (SELECT count(*) FROM rfqs r JOIN deals d ON d.id = r.deal_id
                WHERE r.status = 'sent' AND r.sent_at < upper(w.r) - interval '3 days'
                  AND d.status IN ('rfq_sent', 'quotes_received'))
        ),
        'money', jsonb_build_object(
            'quotes_sent', (SELECT coalesce(jsonb_agg(jsonb_build_object('currency', currency, 'count', c, 'value', v, 'margin', m)), '[]')
                FROM (SELECT currency, count(*) AS c, sum(price) AS v, sum(margin) AS m FROM sent_quotes GROUP BY 1) s),
            'orders_won', (SELECT coalesce(jsonb_agg(jsonb_build_object('currency', currency, 'count', c, 'value', v, 'margin', m)), '[]')
                FROM (SELECT currency, count(*) AS c, sum(price) AS v, sum(margin) AS m FROM pos GROUP BY 1) s),
            'open_supplier_purchases', (SELECT count(*) FROM supplier_purchases WHERE status = 'draft')
        ),
        'agents', jsonb_build_object(
            'actions', (SELECT coalesce(jsonb_object_agg(actor, c), '{}') FROM (
                SELECT actor, count(*) AS c FROM log WHERE actor <> 'system:status' GROUP BY 1) s),
            'drafts_made', (SELECT coalesce(jsonb_object_agg(message_type, c), '{}') FROM (
                SELECT a.message_type, count(*) AS c FROM approvals a, w WHERE a.requested_at <@ w.r GROUP BY 1) s),
            'messages_sent', (SELECT count(*) FROM approvals a, w WHERE a.sent_at <@ w.r),
            'pending_approvals', (SELECT count(*) FROM approvals WHERE status = 'pending'),
            'problem_count', (SELECT count(*) FROM problems),
            'problems', (SELECT coalesce(jsonb_agg(to_jsonb(p) ORDER BY p.occurred_at DESC), '[]')
                FROM (SELECT * FROM problems ORDER BY occurred_at DESC LIMIT 25) p)
        )
    ) FROM w WHERE period IN ('day', 'week', 'month');
$$;

-- One email per finished period. A claim older than 30 minutes without a sent message is retried, at most 3 times.
CREATE TABLE aviation.agent_reports (
    period text NOT NULL CHECK (period IN ('day', 'week', 'month')),
    period_end timestamptz NOT NULL,
    recipient text NOT NULL,
    attempts integer NOT NULL DEFAULT 1,
    claimed_at timestamptz NOT NULL DEFAULT now(),
    sent_at timestamptz,
    gmail_message_id text,
    failure text CHECK (length(failure) <= 300),
    PRIMARY KEY (period, period_end)
);

CREATE FUNCTION aviation.claim_agent_reports()
RETURNS TABLE (period text, period_end timestamptz, recipient text, report jsonb)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    control record;
    to_address text;
BEGIN
    SELECT * INTO control FROM agent_controls WHERE id = 1;
    to_address := coalesce(control.reviewer_email, control.mailbox_address);
    IF NOT FOUND OR control.mode = 'paused' OR to_address IS NULL THEN RETURN; END IF;
    RETURN QUERY
    WITH due AS (
        SELECT p, date_trunc(CASE p WHEN 'day' THEN 'day' WHEN 'week' THEN 'week' ELSE 'month' END, now() AT TIME ZONE 'UTC')
            AT TIME ZONE 'UTC' AS ends
        FROM unnest(ARRAY['day', 'week', 'month']) p
    ), claimed AS (
        INSERT INTO agent_reports AS r (period, period_end, recipient)
        SELECT p, ends, to_address FROM due
        ON CONFLICT ON CONSTRAINT agent_reports_pkey DO UPDATE
            SET attempts = r.attempts + 1, claimed_at = now(), recipient = EXCLUDED.recipient, failure = NULL
            WHERE r.sent_at IS NULL AND r.attempts < 3 AND r.claimed_at < now() - interval '30 minutes'
        RETURNING r.period, r.period_end, r.recipient
    )
    SELECT c.period, c.period_end, c.recipient, aviation.agent_report(c.period, c.period_end) FROM claimed c;
END
$$;

CREATE FUNCTION aviation.record_agent_report(report_period text, report_end timestamptz, message_id text, error text)
RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    UPDATE agent_reports SET sent_at = CASE WHEN message_id IS NULL THEN NULL ELSE now() END,
        gmail_message_id = message_id, failure = left(CASE WHEN message_id IS NULL THEN coalesce(error, 'no message id') END, 300)
    WHERE period = report_period AND period_end = report_end AND sent_at IS NULL
    RETURNING true;
$$;

REVOKE ALL ON FUNCTION aviation.record_agent_error(text, text, text, text), aviation.agent_report(text, timestamptz),
    aviation.claim_agent_reports(), aviation.record_agent_report(text, timestamptz, text, text),
    aviation.audit_deal_status_change() FROM PUBLIC;
DO $$
DECLARE role_name text;
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.agent_report(text, timestamptz) TO aviation_quote;
    END IF;
    FOREACH role_name IN ARRAY ARRAY['aviation_sourcing', 'aviation_intake'] LOOP
        IF EXISTS (SELECT FROM pg_roles WHERE rolname = role_name) THEN
            EXECUTE format('GRANT EXECUTE ON FUNCTION aviation.record_agent_error(text, text, text, text),
                aviation.claim_agent_reports(), aviation.record_agent_report(text, timestamptz, text, text) TO %I', role_name);
        END IF;
    END LOOP;
END
$$;
