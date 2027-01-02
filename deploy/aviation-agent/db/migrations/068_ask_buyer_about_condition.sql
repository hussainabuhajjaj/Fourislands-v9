-- When suppliers only offer another condition than the buyer asked for (deal 28: NE wanted, OH and SV offered), the agent
-- asks the buyer itself (decided 27 December 2026). Until now only the supplier was asked, and the offers stayed flagged.
-- The email names the condition only: never the supplier, the cost or a price. A yes makes the condition acceptable on
-- the deal, so the offer is priced into a buyer quote that still waits for the operator. A no restarts the search.
CREATE TABLE aviation.buyer_condition_questions (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    deal_id bigint NOT NULL REFERENCES aviation.deals,
    conditions text[] NOT NULL CHECK (cardinality(conditions) > 0 AND conditions <@ ARRAY['NE', 'NS', 'OH', 'SV', 'AR']::text[]),
    reminder boolean NOT NULL,
    claimed_at timestamptz NOT NULL DEFAULT now(),
    gmail_draft_id text,
    asked_at timestamptz,
    answer text CHECK (answer IN ('yes', 'no')),
    answered_at timestamptz,
    CHECK ((gmail_draft_id IS NULL) = (asked_at IS NULL))
);
-- One question in preparation per deal.
CREATE UNIQUE INDEX buyer_condition_questions_open ON aviation.buyer_condition_questions (deal_id) WHERE gmail_draft_id IS NULL;

CREATE FUNCTION aviation.buyer_condition_question_body(target_question bigint)
RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT concat_ws(E'\n',
        'Hello,', '',
        CASE WHEN q.reminder THEN 'We are following up on our question about your request for part number '
             ELSE 'Thank you for your request for part number ' END
            || coalesce(p.aliases[1], p.part_number) || ' (quantity ' || d.qty || ', condition ' || d.condition || ').', '',
        'We do not have an offer in the condition you asked for at the moment, but the part is available in this condition: '
            || (SELECT string_agg(CASE c WHEN 'NE' THEN 'new' WHEN 'NS' THEN 'new surplus' WHEN 'OH' THEN 'overhauled'
                    WHEN 'SV' THEN 'serviceable' ELSE 'as removed' END || ' (' || c || ')', ' or ' ORDER BY n)
                FROM unnest(q.conditions) WITH ORDINALITY u(c, n)) || '.', '',
        'Would that be acceptable? If so, please reply to this email and we will prepare our quotation.',
        'If you can only accept the condition you asked for, please tell us and we will keep looking.',
        E'\n' || (SELECT signature FROM agent_controls WHERE id = 1))
    FROM buyer_condition_questions q JOIN deals d ON d.id = q.deal_id JOIN parts p ON p.id = d.part_id
    WHERE q.id = target_question;
$$;

-- Each condition is asked about once per deal, with one reminder after 3 days without any mail from the buyer.
-- Only offers whose single open point is the condition count, so a yes can be quoted right away.
CREATE FUNCTION aviation.claim_buyer_condition_questions(batch integer)
RETURNS TABLE (question_id bigint, deal_id bigint, recipient text, new_subject text, gmail_id text, body text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
#variable_conflict use_column
DECLARE claimed bigint[];
BEGIN
    IF (SELECT c.mode FROM aviation.agent_control() c) NOT IN ('draft', 'send') THEN RETURN; END IF;
    -- A run that failed before its draft was recorded is tried again.
    DELETE FROM buyer_condition_questions q WHERE q.gmail_draft_id IS NULL AND q.claimed_at < now() - interval '15 minutes';

    WITH offered AS (
        SELECT d.id AS deal, array_agg(DISTINCT upper(s.condition)) AS conditions
        FROM deals d JOIN contacts b ON b.id = d.buyer_id
        JOIN rfqs r ON r.deal_id = d.id AND r.status IN ('sent', 'quoted')
        JOIN supplier_quotes s ON s.rfq_id = r.id
        WHERE d.status = 'rfq_sent' AND b.email NOT LIKE '%@email-needed.invalid'
          AND s.review_reasons = '{condition_not_accepted}' AND s.price IS NOT NULL
          AND (s.valid_until IS NULL OR s.valid_until > now())
          AND upper(s.condition) IN ('NE', 'NS', 'OH', 'SV', 'AR')
        GROUP BY d.id
    ), due AS (
        SELECT o.deal, ARRAY(
            SELECT c FROM unnest(ARRAY['NE', 'NS', 'OH', 'SV', 'AR']) WITH ORDINALITY u(c, n)
            WHERE c = ANY (o.conditions)
              AND NOT EXISTS (SELECT FROM buyer_condition_questions q WHERE q.deal_id = o.deal AND c = ANY (q.conditions))
            ORDER BY n) AS conditions, false AS reminder
        FROM offered o
        UNION ALL
        SELECT q.deal_id, q.conditions, true
        FROM buyer_condition_questions q JOIN offered o ON o.deal = q.deal_id AND o.conditions && q.conditions
        JOIN approvals a ON a.deal_id = q.deal_id AND a.gmail_draft_id = q.gmail_draft_id
        WHERE NOT q.reminder AND q.answer IS NULL AND a.sent_at <= now() - interval '3 days'
          AND NOT EXISTS (SELECT FROM buyer_condition_questions n WHERE n.deal_id = q.deal_id AND n.id > q.id)
          AND NOT EXISTS (SELECT FROM email_messages m WHERE m.deal_id = q.deal_id AND m.category = 'buyer_mail'
                          AND m.received_at >= q.asked_at)
    ), inserted AS (
        INSERT INTO buyer_condition_questions (deal_id, conditions, reminder)
        SELECT x.deal, x.conditions, x.reminder FROM due x WHERE cardinality(x.conditions) > 0
        ORDER BY x.reminder, x.deal LIMIT least(greatest(batch, 1), 10)
        ON CONFLICT DO NOTHING
        RETURNING id
    )
    SELECT array_agg(i.id) INTO claimed FROM inserted i;

    RETURN QUERY
    SELECT q.id, q.deal_id, b.email, 'Your request for ' || coalesce(p.aliases[1], p.part_number),
        -- The buyer's newest email, to answer in the same thread.
        (SELECT m.gmail_id FROM email_messages m WHERE m.deal_id = q.deal_id AND m.category IN ('buyer_mail', 'buy_request')
         ORDER BY m.received_at DESC, m.gmail_id DESC LIMIT 1),
        aviation.buyer_condition_question_body(q.id)
    FROM buyer_condition_questions q JOIN deals d ON d.id = q.deal_id
    JOIN contacts b ON b.id = d.buyer_id JOIN parts p ON p.id = d.part_id
    WHERE q.id = ANY (claimed) ORDER BY q.id;
END
$$;

CREATE FUNCTION aviation.record_buyer_condition_question(target_question bigint, draft_id text, thread text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    asked buyer_condition_questions%ROWTYPE;
    queued bigint;
BEGIN
    IF draft_id IS NULL OR draft_id !~ '^[A-Za-z0-9_-]{1,128}$' THEN RETURN NULL; END IF;
    UPDATE buyer_condition_questions SET gmail_draft_id = draft_id, asked_at = now()
    WHERE id = target_question AND gmail_draft_id IS NULL RETURNING * INTO asked;
    IF NOT FOUND THEN RETURN NULL; END IF;
    -- The buyer's answer is linked to the deal by this thread, whoever at the buyer writes it.
    UPDATE deals SET gmail_thread_id = thread
    WHERE id = asked.deal_id AND gmail_thread_id IS NULL AND thread ~ '^[A-Za-z0-9_-]{1,128}$';
    INSERT INTO approvals (deal_id, message_type, gmail_draft_id)
    VALUES (asked.deal_id, 'buyer_condition_question', draft_id) RETURNING id INTO queued;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (asked.deal_id, 'agent:buyer-follow-up', 'buyer_condition_question_drafted',
        jsonb_build_object('conditions', asked.conditions, 'reminder', asked.reminder),
        jsonb_build_object('approval_id', queued, 'gmail_draft_id', draft_id));
    RETURN queued;
END
$$;

-- The buyer reader (040) also gets the conditions we last asked about, so it can understand a plain "yes, please quote".
DROP FUNCTION aviation.claim_buyer_context(integer);
CREATE FUNCTION aviation.open_condition_question(target_deal bigint, target_gmail text)
RETURNS bigint
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT q.id FROM buyer_condition_questions q JOIN email_messages m ON m.gmail_id = target_gmail
    WHERE q.deal_id = target_deal AND q.answer IS NULL AND q.asked_at <= m.received_at
    ORDER BY q.id DESC LIMIT 1;
$$;
CREATE FUNCTION aviation.claim_buyer_context(batch integer)
RETURNS TABLE (gmail_id text, deal_id bigint, asked_conditions text)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH claimed AS (
        INSERT INTO buyer_context_reviews (gmail_id, deal_id)
        SELECT DISTINCT ON (m.deal_id) m.gmail_id, m.deal_id FROM email_messages m JOIN deals d ON d.id = m.deal_id
        WHERE m.category IN ('buyer_mail', 'buy_request') AND d.status IN ('new', 'sourcing', 'rfq_sent', 'quotes_received')
          AND (SELECT c.mode FROM aviation.agent_control() c) IN ('draft', 'send')
          AND NOT EXISTS (SELECT FROM buyer_context_reviews r WHERE r.gmail_id = m.gmail_id)
        ORDER BY m.deal_id, m.received_at, m.gmail_id LIMIT least(greatest(batch, 1), 10)
        ON CONFLICT DO NOTHING
        RETURNING gmail_id, deal_id)
    SELECT c.gmail_id, c.deal_id, (SELECT array_to_string(q.conditions, ', ') FROM buyer_condition_questions q
        WHERE q.id = aviation.open_condition_question(c.deal_id, c.gmail_id))
    FROM claimed c;
$$;

-- facts: condition_answer yes|no|null and conditions, both already checked against the buyer's text.
CREATE FUNCTION aviation.record_buyer_condition_answer(target_deal bigint, target_gmail text, facts jsonb)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    question buyer_condition_questions%ROWTYPE;
    said text := facts->>'condition_answer';
    named text[];
BEGIN
    SELECT * INTO question FROM buyer_condition_questions WHERE id = aviation.open_condition_question(target_deal, target_gmail) FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    IF said IS NULL OR said NOT IN ('yes', 'no') THEN
        INSERT INTO audit_log (deal_id, actor, action, input, output)
        VALUES (target_deal, 'agent:buyer-context', 'buyer_reply_needs_review', jsonb_build_object('gmail_id', target_gmail),
            jsonb_build_object('note', 'the buyer wrote after we asked about condition ' || array_to_string(question.conditions, ', ')
                || ', without a clear yes or no'));
        RETURN;
    END IF;
    IF said = 'yes' THEN
        named := ARRAY(SELECT x FROM jsonb_array_elements_text(coalesce(facts->'conditions', '[]')) x WHERE x IN ('NE', 'NS', 'OH', 'SV', 'AR'));
        IF cardinality(named) = 0 THEN named := question.conditions; END IF;
        UPDATE deals d SET alternate_conditions = ARRAY(
            SELECT c FROM unnest(ARRAY['NE', 'NS', 'OH', 'SV', 'AR']) WITH ORDINALITY u(c, n)
            WHERE c = ANY (d.alternate_conditions || named) AND c IS DISTINCT FROM upper(d.condition) ORDER BY n)
        WHERE d.id = target_deal;
    END IF;
    UPDATE buyer_condition_questions SET answer = said, answered_at = now()
    WHERE deal_id = target_deal AND answer IS NULL AND gmail_draft_id IS NOT NULL;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (target_deal, 'agent:buyer-context', 'buyer_condition_answered', jsonb_build_object('gmail_id', target_gmail),
        jsonb_build_object('asked', question.conditions, 'answer', said, 'accepted', named));
END
$$;

-- Whoever makes a condition acceptable (the buyer's answer or the deal page), offers held only for it are released.
CREATE FUNCTION aviation.release_accepted_offers()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
BEGIN
    WITH released AS (
        UPDATE supplier_quotes q SET review_reasons = array_remove(q.review_reasons, 'condition_not_accepted'),
            confidence = CASE WHEN q.review_reasons = '{condition_not_accepted}' THEN 1 ELSE q.confidence END
        FROM rfqs r
        WHERE r.id = q.rfq_id AND r.deal_id = NEW.id AND 'condition_not_accepted' = ANY (q.review_reasons)
          AND upper(q.condition) = ANY (NEW.alternate_conditions)
        RETURNING q.rfq_id, q.review_reasons
    )
    UPDATE rfqs r SET status = 'quoted' FROM released x
    WHERE r.id = x.rfq_id AND x.review_reasons = '{}' AND r.status = 'sent';
    IF FOUND THEN
        UPDATE deals SET status = 'quotes_received' WHERE id = NEW.id AND status = 'rfq_sent';
    END IF;
    RETURN NULL;
END
$$;
CREATE TRIGGER deals_release_accepted_offers AFTER UPDATE OF alternate_conditions ON aviation.deals
    FOR EACH ROW WHEN (OLD.alternate_conditions IS DISTINCT FROM NEW.alternate_conditions)
    EXECUTE FUNCTION aviation.release_accepted_offers();

-- The quotation states the offered condition, which may now differ from the one first requested.
DROP FUNCTION aviation.customer_quote_export_input(bigint);
CREATE FUNCTION aviation.customer_quote_export_input(target_quote bigint)
RETURNS TABLE (
    id bigint, quote_number text, buyer_id bigint, buyer_email text, buyer_company text, part_number text,
    quantity integer, price text, currency text, client_id text, currency_id text,
    invoice_ninja_quote_id text, gmail_draft_id text, condition text
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT q.id, 'FI-' || q.deal_id || '-V' || q.version, c.id, c.email, c.company,
           coalesce(p.aliases[1], p.part_number), d.qty, q.price::text,
           q.currency, m.client_id, m.currency_id, q.invoice_ninja_quote_id, q.gmail_draft_id, upper(s.condition)
    FROM customer_quotes q JOIN deals d ON d.id = q.deal_id
    JOIN parts p ON p.id = d.part_id JOIN contacts c ON c.id = d.buyer_id
    JOIN invoice_ninja_clients m ON m.buyer_id = d.buyer_id AND m.currency = q.currency
    LEFT JOIN supplier_quotes s ON s.id = q.supplier_quote_id
    WHERE q.id = target_quote AND q.status = 'draft' AND q.request_key IS NOT NULL
      AND q.export_approved_at IS NOT NULL
      AND d.status IN ('quotes_received','quoted') AND c.type = 'buyer';
$$;

ALTER TABLE aviation.agent_controls DROP CONSTRAINT agent_controls_auto_send_types_check,
    ADD CONSTRAINT agent_controls_auto_send_types_check CHECK (auto_send_types <@
        ARRAY['intake_acknowledgement', 'supplier_rfq', 'supplier_follow_up', 'supplier_chase', 'buyer_condition_question']::text[]);
-- On where the agent already runs the supplier side by itself.
WITH switched AS (
    UPDATE aviation.agent_controls SET auto_send_types = auto_send_types || 'buyer_condition_question'::text
    WHERE 'supplier_follow_up' = ANY (auto_send_types) RETURNING auto_send_types)
INSERT INTO aviation.audit_log (actor, action, output)
SELECT 'migration:068', 'agent_send_policy_changed', jsonb_build_object('auto_send_types', auto_send_types) FROM switched;

DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.set_agent_send_policy(text[],text[],text)', '''supplier_chase'']::text[]', '''supplier_chase'', ''buyer_condition_question'']::text[]'],
        ['aviation.record_buyer_context(text,jsonb,text)', '    RETURN result;', '    PERFORM aviation.record_buyer_condition_answer(wanted.id, target_gmail, facts);
    RETURN result;'],
        -- An accepted alternate condition can be priced, under the margin rules of the offered condition.
        ['aviation.quote_margin_input(bigint,bigint,text,integer,bigint)', '''condition'', d.condition,', '''condition'', upper(sq.condition),'],
        ['aviation.quote_margin_input(bigint,bigint,text,integer,bigint)', 'upper(m.condition) = upper(d.condition)', 'upper(m.condition) = upper(sq.condition)'],
        ['aviation.quote_margin_input(bigint,bigint,text,integer,bigint)', 'upper(sq.condition) = upper(d.condition)',
         '(upper(sq.condition) = upper(d.condition) OR upper(sq.condition) = ANY (d.alternate_conditions))'],
        -- Offers in a condition the buyer refused no longer stop the search for others.
        ['aviation.next_supplier_search(bigint,integer)', 'JOIN supplier_quotes q ON q.rfq_id = r.id WHERE r.deal_id = d.id)',
         'JOIN supplier_quotes q ON q.rfq_id = r.id WHERE r.deal_id = d.id
                AND NOT (''condition_not_accepted'' = ANY (q.review_reasons) AND EXISTS (SELECT FROM buyer_condition_questions b
                    WHERE b.deal_id = d.id AND b.answer = ''no'' AND upper(q.condition) = ANY (b.conditions))))'],
        ['aviation.panel_agent_board()', 'SELECT q.*, s.supplier_note FROM customer_quotes q', 'SELECT q.*, s.supplier_note, upper(s.condition) AS offered FROM customer_quotes q'],
        ['aviation.panel_agent_board()', 'cq.price || coalesce(', 'cq.price || CASE WHEN cq.offered <> upper(d.condition)
                        THEN ''; condition '' || cq.offered || '', not '' || d.condition ELSE '''' END || coalesce('],
        -- The join first: each edit is applied on its own.
        ['aviation.panel_agent_board()', '    CROSS JOIN LATERAL (SELECT count(*) AS waiting', '    LEFT JOIN LATERAL (
        SELECT b.* FROM buyer_condition_questions b WHERE b.deal_id = d.id AND b.asked_at IS NOT NULL ORDER BY b.id DESC LIMIT 1
    ) bq ON true
    CROSS JOIN LATERAL (SELECT count(*) AS waiting'],
        ['aviation.panel_agent_board()', '            WHEN d.status = ''rfq_sent''
                AND NOT EXISTS (SELECT FROM rfqs r', '            WHEN d.status = ''rfq_sent'' AND bq.answer IS NULL AND bq.id IS NOT NULL
                THEN ''Buyer: answer whether condition '' || array_to_string(bq.conditions, '' or '') || '' is acceptable (asked ''
                    || to_char(bq.asked_at, ''FMDD Mon'') || '')''
            WHEN d.status = ''rfq_sent'' AND bq.answer = ''no''
                THEN coalesce(''Agent: the buyer accepts '' || d.condition || '' only; searching for others on ''
                        || to_char(aviation.next_supplier_search(d.id, 3), ''FMDD Mon''),
                    ''You: the buyer accepts '' || d.condition || '' only; add another supplier or close the deal'')
            WHEN d.status = ''rfq_sent''
                AND NOT EXISTS (SELECT FROM rfqs r']
    ];
    i integer;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '068: % does not contain % exactly once', edits[i][1], edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;

REVOKE ALL ON FUNCTION aviation.buyer_condition_question_body(bigint), aviation.claim_buyer_condition_questions(integer),
    aviation.record_buyer_condition_question(bigint, text, text), aviation.open_condition_question(bigint, text),
    aviation.claim_buyer_context(integer), aviation.record_buyer_condition_answer(bigint, text, jsonb),
    aviation.release_accepted_offers(), aviation.customer_quote_export_input(bigint) FROM PUBLIC;
DO $$
DECLARE role_name text;
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.customer_quote_export_input(bigint) TO aviation_quote;
    END IF;
    FOREACH role_name IN ARRAY ARRAY['aviation_sourcing', 'aviation_intake'] LOOP
        IF EXISTS (SELECT FROM pg_roles WHERE rolname = role_name) THEN
            EXECUTE format('GRANT EXECUTE ON FUNCTION aviation.claim_buyer_condition_questions(integer), '
                || 'aviation.record_buyer_condition_question(bigint, text, text), aviation.claim_buyer_context(integer) TO %I', role_name);
        END IF;
    END LOOP;
END
$$;
