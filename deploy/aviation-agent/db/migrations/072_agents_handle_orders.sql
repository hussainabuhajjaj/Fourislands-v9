-- Decided 27 December 2026: a buyer's purchase order that matches our quote exactly is recorded and invoiced by the agent,
-- and the supplier is ordered from without approval up to agent_controls.auto_order_limit (USD). Anything that differs waits
-- for the operator. Payments, shipping and certificates stay with the operator. A quoted buyer who is silent is reminded twice.
ALTER TABLE aviation.supplier_purchases
    ADD COLUMN agent_claimed_at timestamptz,
    ADD COLUMN agent_attempts integer NOT NULL DEFAULT 0,
    ADD COLUMN gmail_draft_id text CHECK (gmail_draft_id ~ '^[A-Za-z0-9_-]{1,128}$');

ALTER TABLE aviation.buyer_reply_reviews DROP CONSTRAINT buyer_reply_reviews_outcome_check,
    ADD CONSTRAINT buyer_reply_reviews_outcome_check CHECK (outcome IN ('claimed', 'failed', 'no_offer', 'currency_mismatch',
        'not_eligible', 'accept', 'counter', 'refer', 'order', 'order_mismatch'));

-- facts: what the AI copied from the buyer's email or attached PDF. It is never told what we expect, and every value must
-- equal our quote. authenticated: Gmail verified the sender's domain (DMARC), so a forged From cannot place an order.
CREATE FUNCTION aviation.record_buyer_message(target_gmail text, offer text, offer_currency text, failure text, facts jsonb)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    review buyer_reply_reviews%ROWTYPE;
    quoted customer_quotes%ROWTYPE;
    wanted record;
    problems text[];
    po bigint;
BEGIN
    IF facts IS NULL OR failure IS NOT NULL THEN
        RETURN aviation.record_buyer_reply(target_gmail, offer, offer_currency, failure);
    END IF;
    SELECT * INTO review FROM buyer_reply_reviews WHERE gmail_id = target_gmail AND outcome = 'claimed' FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT * INTO quoted FROM customer_quotes WHERE deal_id = review.deal_id AND status = 'sent' ORDER BY version DESC LIMIT 1;
    SELECT d.qty, d.status, p.part_number || p.aliases AS names INTO wanted
    FROM deals d JOIN parts p ON p.id = d.part_id WHERE d.id = review.deal_id;

    problems := array_remove(ARRAY[
        CASE WHEN (SELECT c.auto_order_limit FROM agent_controls c WHERE c.id = 1 AND c.mode = 'send') IS NULL THEN 'automatic orders are off' END,
        CASE WHEN wanted.status <> 'quoted' OR quoted.invoice_ninja_quote_id IS NULL THEN 'no issued quote to order from' END,
        CASE WHEN (facts->>'authenticated')::boolean IS NOT TRUE THEN 'the sender could not be verified' END,
        CASE WHEN length(btrim(coalesce(facts->>'po_number', ''))) NOT BETWEEN 1 AND 160 THEN 'no PO number' END,
        CASE WHEN facts->>'lines' IS DISTINCT FROM '1' THEN 'not exactly one line item' END,
        CASE WHEN upper(facts->>'currency') IS DISTINCT FROM quoted.currency THEN 'currency differs' END,
        CASE WHEN coalesce(facts->>'total', '') !~ '^\d{1,14}(\.\d{1,4})?$' THEN 'no total'
             WHEN (facts->>'total')::numeric IS DISTINCT FROM quoted.price THEN 'total ' || (facts->>'total') || ' is not our price' END,
        CASE WHEN facts->>'quantity' IS DISTINCT FROM wanted.qty::text THEN 'quantity differs' END,
        CASE WHEN regexp_replace(upper(coalesce(facts->>'part_number', '')), '[[:space:]-]', '', 'g') <> ALL (
                 SELECT regexp_replace(upper(n), '[[:space:]-]', '', 'g') FROM unnest(wanted.names) n) THEN 'part number differs' END
    ], NULL);
    IF cardinality(problems) = 0 THEN
        po := aviation.record_panel_buyer_po(review.deal_id, quoted.id, facts->>'po_number', target_gmail, 'agent:orders');
        IF po IS NULL THEN problems := ARRAY['the deal already has another order']; END IF;
    END IF;

    UPDATE buyer_reply_reviews SET outcome = CASE WHEN po IS NULL THEN 'order_mismatch' ELSE 'order' END,
        note = left(array_to_string(problems, '; '), 300), reviewed_at = now() WHERE gmail_id = target_gmail;
    IF po IS NULL THEN
        INSERT INTO audit_log (deal_id, actor, action, input, output)
        VALUES (review.deal_id, 'agent:orders', 'buyer_order_needs_review', jsonb_build_object('gmail_id', target_gmail),
            jsonb_build_object('note', 'the buyer sent an order: ' || array_to_string(problems, '; '), 'po_number', left(facts->>'po_number', 160)));
    END IF;
    RETURN CASE WHEN po IS NULL THEN 'order_mismatch' ELSE 'order' END;
END
$$;

-- Whether the agent may place this supplier order itself: the price it was quoted, still valid, within the limit.
CREATE FUNCTION aviation.routine_supplier_purchase(target_purchase bigint)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT EXISTS (
        SELECT FROM supplier_purchases p
        JOIN buyer_purchase_orders b ON b.id = p.buyer_purchase_order_id AND b.invoice_ninja_invoice_id IS NOT NULL
        JOIN deals d ON d.id = b.deal_id AND d.status = 'po_received'
        JOIN supplier_quotes s ON s.id = p.supplier_quote_id AND cardinality(s.review_reasons) = 0
        JOIN agent_controls c ON c.id = 1 AND c.mode = 'send'
        WHERE p.id = target_purchase AND p.status = 'draft' AND p.approved_at IS NULL
          AND p.currency = 'USD' AND p.unit_cost > 0 AND p.unit_cost * p.quantity <= c.auto_order_limit
          AND (s.valid_until IS NULL OR s.valid_until > now())
          AND NOT aviation.offer_price_changed(s.id, p.unit_cost, p.currency)
          AND coalesce(s.supplier_note, '') !~* '\m(exchange|core|repair|lease|loan|deposit|prepay|licen[cs]e|itar|as[ -]is|no trace)');
$$;

-- What the order agent does next: turn a recorded buyer PO into an invoice, or issue the supplier order.
CREATE FUNCTION aviation.claim_order_steps(batch integer)
RETURNS TABLE (step text, id bigint)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH orders AS (
        UPDATE supplier_purchases p SET agent_claimed_at = now(), agent_attempts = p.agent_attempts + 1
        WHERE p.id IN (SELECT x.id FROM supplier_purchases x
            WHERE (SELECT c.mode FROM aviation.agent_control() c) = 'send' AND x.gmail_draft_id IS NULL AND x.agent_attempts < 5
              AND (x.agent_claimed_at IS NULL OR x.agent_claimed_at < now() - interval '15 minutes')
              AND (aviation.routine_supplier_purchase(x.id) OR x.approved_by = 'agent:auto')
            ORDER BY x.id LIMIT least(greatest(batch, 1), 10) FOR UPDATE SKIP LOCKED)
        RETURNING p.id
    )
    SELECT 'issue', o.id FROM orders o
    UNION ALL
    -- The conversion claims itself once (012); a failed one waits for the operator.
    SELECT 'convert', b.id FROM buyer_purchase_orders b JOIN deals d ON d.id = b.deal_id AND d.status = 'quoted'
    WHERE (SELECT c.mode FROM aviation.agent_control() c) = 'send'
      AND b.verified_by = 'agent:orders' AND b.conversion_claimed_at IS NULL;
$$;

CREATE FUNCTION aviation.agent_supplier_order(target_purchase bigint)
RETURNS TABLE (deal_id bigint, supplier_name text, supplier_email text, currency text, vendor_id text, purchase_order_id text,
    approved boolean, number text, rfq_id bigint, part_number text, quantity integer, unit_cost text, condition text, certificates text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT d.id, c.company, c.email, p.currency, p.invoice_ninja_vendor_id, p.invoice_ninja_purchase_order_id,
        p.approved_at IS NOT NULL, 'FI-SPO-' || p.id, s.rfq_id, coalesce(t.aliases[1], t.part_number), p.quantity,
        p.unit_cost::text, upper(s.condition), array_to_string(s.certs_offered, ', ')
    FROM supplier_purchases p JOIN buyer_purchase_orders b ON b.id = p.buyer_purchase_order_id
    JOIN deals d ON d.id = b.deal_id AND d.status = 'po_received' JOIN parts t ON t.id = d.part_id
    JOIN contacts c ON c.id = p.supplier_id JOIN supplier_quotes s ON s.id = p.supplier_quote_id
    WHERE p.id = target_purchase AND p.gmail_draft_id IS NULL AND p.agent_claimed_at IS NOT NULL
      AND (aviation.routine_supplier_purchase(p.id) OR p.approved_by = 'agent:auto');
$$;

-- The order's approval covers its email: the sender agent sends the draft, once.
CREATE FUNCTION aviation.record_supplier_order_draft(target_purchase bigint, draft_id text)
RETURNS bigint
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH drafted AS (
        UPDATE supplier_purchases p SET gmail_draft_id = draft_id
        FROM buyer_purchase_orders b WHERE b.id = p.buyer_purchase_order_id AND p.id = target_purchase
          AND p.gmail_draft_id IS NULL AND p.approved_by = 'agent:auto' AND p.invoice_ninja_purchase_order_id IS NOT NULL
          AND draft_id ~ '^[A-Za-z0-9_-]{1,128}$'
        RETURNING b.deal_id, p.id
    ), queued AS (
        INSERT INTO approvals (deal_id, message_type, gmail_draft_id, status, decided_at, decided_by)
        SELECT deal_id, 'supplier_order', draft_id, 'approved', now(), 'agent:auto' FROM drafted RETURNING id, deal_id
    ), logged AS (
        INSERT INTO audit_log (deal_id, actor, action, input, output)
        SELECT q.deal_id, 'agent:orders', 'supplier_order_drafted', jsonb_build_object('supplier_purchase_id', target_purchase),
            jsonb_build_object('approval_id', q.id) FROM queued q
    )
    SELECT id FROM queued;
$$;

-- A sent quote without any answer: a reminder in our own quote's thread after 3 days, twice at most.
CREATE TABLE aviation.buyer_quote_reminders (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    quote_id bigint NOT NULL REFERENCES aviation.customer_quotes(id),
    claimed_at timestamptz NOT NULL DEFAULT now(),
    gmail_draft_id text,
    drafted_at timestamptz
);
CREATE UNIQUE INDEX ON aviation.buyer_quote_reminders (quote_id) WHERE gmail_draft_id IS NULL;

CREATE FUNCTION aviation.claim_buyer_quote_reminders(batch integer)
RETURNS TABLE (question_id bigint, recipient text, gmail_id text, body text)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    -- A run that failed before its draft was recorded is tried again.
    DELETE FROM buyer_quote_reminders WHERE gmail_draft_id IS NULL AND claimed_at < now() - interval '15 minutes';
    WITH silent AS (
        SELECT q.id, q.version, q.deal_id, a.gmail_message_id FROM customer_quotes q
        JOIN deals d ON d.id = q.deal_id AND d.status = 'quoted'
        JOIN approvals a ON a.deal_id = d.id AND a.message_type = 'customer_quote' AND a.gmail_draft_id = q.gmail_draft_id
            AND a.gmail_message_id IS NOT NULL
        WHERE q.status = 'sent' AND (SELECT c.mode FROM aviation.agent_control() c) IN ('draft', 'send')
          AND NOT EXISTS (SELECT FROM customer_quotes n WHERE n.deal_id = q.deal_id AND n.version > q.version)
          AND NOT EXISTS (SELECT FROM buyer_purchase_orders b WHERE b.deal_id = d.id)
          AND NOT EXISTS (SELECT FROM email_messages m WHERE m.deal_id = d.id AND m.category = 'buyer_mail' AND m.received_at > a.sent_at)
          AND (SELECT count(*) FROM buyer_quote_reminders r WHERE r.quote_id = q.id) < 2
          AND greatest(a.sent_at, (SELECT max(r.drafted_at) FROM buyer_quote_reminders r WHERE r.quote_id = q.id)) <= now() - interval '3 days'
        ORDER BY q.id LIMIT least(greatest(batch, 1), 10)
    ), claimed AS (
        INSERT INTO buyer_quote_reminders (quote_id) SELECT id FROM silent ON CONFLICT DO NOTHING RETURNING id, quote_id
    )
    SELECT c.id, b.email, s.gmail_message_id, concat_ws(E'\n',
        'Hello,', '',
        'We are following up on our quotation FI-' || s.deal_id || '-V' || s.version || ' for part number '
            || coalesce(p.aliases[1], p.part_number) || ', quantity ' || d.qty || '.', '',
        'Would you like to go ahead? To order, please reply with your purchase order. If something does not fit, such as the '
            || 'price or the lead time, let us know what you need and we will see what we can do.',
        E'\n' || (SELECT signature FROM agent_controls WHERE id = 1))
    FROM claimed c JOIN silent s ON s.id = c.quote_id JOIN deals d ON d.id = s.deal_id
    JOIN contacts b ON b.id = d.buyer_id JOIN parts p ON p.id = d.part_id;
$$;

CREATE FUNCTION aviation.record_buyer_quote_reminder(target_reminder bigint, draft_id text)
RETURNS bigint
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH drafted AS (
        UPDATE buyer_quote_reminders r SET gmail_draft_id = draft_id, drafted_at = now() FROM customer_quotes q
        WHERE r.id = target_reminder AND r.gmail_draft_id IS NULL AND q.id = r.quote_id AND draft_id ~ '^[A-Za-z0-9_-]{1,128}$'
        RETURNING q.deal_id, q.version
    ), queued AS (
        INSERT INTO approvals (deal_id, message_type, gmail_draft_id) SELECT deal_id, 'buyer_quote_reminder', draft_id FROM drafted
        RETURNING id, deal_id
    ), logged AS (
        INSERT INTO audit_log (deal_id, actor, action, input, output)
        SELECT q.deal_id, 'agent:buyer-follow-up', 'buyer_quote_reminder_drafted', jsonb_build_object('version', d.version),
            jsonb_build_object('approval_id', q.id) FROM queued q CROSS JOIN drafted d
    )
    SELECT id FROM queued;
$$;

REVOKE ALL ON aviation.buyer_quote_reminders FROM PUBLIC;
REVOKE ALL ON FUNCTION aviation.record_buyer_message(text, text, text, text, jsonb), aviation.routine_supplier_purchase(bigint),
    aviation.claim_order_steps(integer), aviation.agent_supplier_order(bigint), aviation.record_supplier_order_draft(bigint, text),
    aviation.claim_buyer_quote_reminders(integer), aviation.record_buyer_quote_reminder(bigint, text) FROM PUBLIC;

ALTER TABLE aviation.agent_controls DROP CONSTRAINT agent_controls_auto_send_types_check,
    ADD CONSTRAINT agent_controls_auto_send_types_check CHECK (auto_send_types <@ ARRAY['intake_acknowledgement', 'supplier_rfq',
        'supplier_follow_up', 'supplier_chase', 'buyer_condition_question', 'buyer_quote_reminder']::text[]);

DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.set_agent_send_policy(text[],text[],text)', '''buyer_condition_question'']', '''buyer_condition_question'', ''buyer_quote_reminder'']'],
        ['aviation.record_panel_buyer_po(bigint,bigint,text,text,text)', '''^admin:[1-9][0-9]*$''', '''^(admin:[1-9][0-9]*|agent:orders)$'''],
        ['aviation.approve_panel_supplier_purchase(bigint,bigint,text,text,text)', 'reviewer !~ ''^admin:[1-9][0-9]*$''',
         '(reviewer !~ ''^admin:[1-9][0-9]*$'' AND NOT (reviewer = ''agent:auto'' AND aviation.routine_supplier_purchase(target_purchase)))'],
        ['aviation.panel_agent_board()', 'WHEN d.status = ''quoted'' AND d.target_waived_at IS NOT NULL',
         'WHEN d.status = ''quoted'' AND po.id IS NOT NULL THEN CASE
                WHEN po.conversion_claimed_at < now() - interval ''15 minutes'' OR po.verified_by NOT LIKE ''agent:%''
                    THEN ''You: invoice the buyer''''s order '' || po.po_number || ''; check it in Invoice Ninja''
                ELSE ''Agent: invoicing the buyer''''s order '' || po.po_number END
            WHEN d.status = ''po_received'' AND sp.id IS NOT NULL THEN CASE
                WHEN sp.gmail_draft_id IS NOT NULL OR (sp.approved_at IS NOT NULL AND sp.approved_by <> ''agent:auto'')
                    THEN ''You: record the supplier''''s confirmation, payment and shipping''
                WHEN sp.agent_attempts >= 5 THEN ''You: the supplier order could not be issued; check it in Invoice Ninja''
                WHEN sp.approved_at IS NOT NULL OR aviation.routine_supplier_purchase(sp.id)
                    THEN ''Agent: ordering from the supplier ('' || sp.currency || '' '' || sp.unit_cost * sp.quantity || '')''
                ELSE ''You: approve the supplier order ('' || sp.currency || '' '' || sp.unit_cost * sp.quantity || '')'' END
            WHEN d.status = ''quoted'' AND d.target_waived_at IS NOT NULL'],
        ['aviation.panel_agent_board()', 'after 7 days without a reply''', 'after 7 days without a reply''
            WHEN d.status = ''quoted'' THEN ''Buyer: answer our quote; the agent reminds them twice'''],
        ['aviation.panel_agent_board()', 'CROSS JOIN LATERAL (SELECT count(*) AS waiting',
         'LEFT JOIN buyer_purchase_orders po ON po.deal_id = d.id
    LEFT JOIN supplier_purchases sp ON sp.buyer_purchase_order_id = po.id
    CROSS JOIN LATERAL (SELECT count(*) AS waiting']
    ];
    i integer;
    def text;
BEGIN
    -- The joins come last in the list but must exist before the steps that use them.
    FOREACH i IN ARRAY ARRAY[1, 2, 3, 6, 4, 5] LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '072: % does not contain % exactly once', edits[i][1], edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.agent_supplier_order(bigint) TO aviation_quote;
    END IF;
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_intake') THEN
        GRANT EXECUTE ON FUNCTION aviation.record_buyer_message(text, text, text, text, jsonb), aviation.claim_order_steps(integer),
            aviation.record_supplier_order_draft(bigint, text), aviation.claim_buyer_quote_reminders(integer),
            aviation.record_buyer_quote_reminder(bigint, text) TO aviation_intake;
    END IF;
END
$migration$;

-- Reminders to buyers follow the condition questions the operator already lets the agents send.
WITH switched AS (
    UPDATE aviation.agent_controls SET auto_send_types = auto_send_types || 'buyer_quote_reminder'::text
    WHERE 'buyer_condition_question' = ANY (auto_send_types) RETURNING auto_send_types)
INSERT INTO aviation.audit_log (actor, action, output)
SELECT 'migration:072', 'agent_send_policy_changed', jsonb_build_object('auto_send_types', auto_send_types) FROM switched;
