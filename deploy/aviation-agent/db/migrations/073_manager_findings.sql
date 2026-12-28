-- Mistakes the deal manager found on 28 December 2026:
-- 1. A supplier was recorded as "no answer" although the reminder never left (deals 26 and 28), and the record stayed after
--    the reminder was sent again. It now needs a reminder that left, and only counts until the next one.
-- 2. The supplier finder asked a company already on the deal again under another address (deal 12).
-- 3. The report counted waiting drafts only, not the deals the board shows as waiting for the operator.
CREATE FUNCTION aviation.chase_rfq(target_approval bigint)
RETURNS bigint
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT (l.input->>'rfq_id')::bigint FROM approvals a JOIN audit_log l ON l.deal_id = a.deal_id
    WHERE a.id = target_approval AND l.action = 'supplier_chase_drafted' AND l.output->>'approval_id' = a.id::text;
$$;

CREATE FUNCTION aviation.rfq_unanswered(target_rfq bigint)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT EXISTS (SELECT FROM rfqs r JOIN audit_log l ON l.deal_id = r.deal_id
        WHERE r.id = target_rfq AND l.action = 'supplier_no_answer' AND l.input->>'rfq_id' = r.id::text
          AND l.occurred_at >= coalesce(r.last_follow_up_at, r.sent_at, '-infinity'));
$$;

CREATE FUNCTION aviation.company_on_deal(target_deal bigint, company_name text, contact_email text)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT EXISTS (SELECT FROM contacts c
        WHERE c.id IN (SELECT d.buyer_id FROM deals d WHERE d.id = target_deal
                       UNION SELECT l.supplier_id FROM deal_supplier_listings l WHERE l.deal_id = target_deal
                       UNION SELECT r.supplier_id FROM rfqs r WHERE r.deal_id = target_deal)
          AND (nullif(regexp_replace(lower(c.company), '[^a-z0-9]', '', 'g'), '') = regexp_replace(lower(company_name), '[^a-z0-9]', '', 'g')
               -- PartsRFQ relays mail for many sellers.
               OR (aviation.company_domain(c.email) = aviation.company_domain(contact_email)
                   AND aviation.company_domain(contact_email) <> 'app.partsrfq.com')));
$$;

REVOKE ALL ON FUNCTION aviation.chase_rfq(bigint), aviation.rfq_unanswered(bigint), aviation.company_on_deal(bigint, text, text) FROM PUBLIC;

DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.record_unanswered_rfqs()', 'NOT EXISTS (SELECT FROM audit_log l WHERE l.deal_id = r.deal_id AND l.action = ''supplier_no_answer''
                          AND l.input->>''rfq_id'' = r.id::text)',
         'NOT aviation.rfq_unanswered(r.id)
          AND (SELECT p.send_error IS NULL FROM approvals p WHERE p.deal_id = r.deal_id AND p.message_type = ''supplier_chase''
               AND aviation.chase_rfq(p.id) = r.id ORDER BY p.id DESC LIMIT 1) IS NOT FALSE'],
        ['aviation.claim_supplier_chases(integer)', 'NOT EXISTS (SELECT FROM audit_log l WHERE l.deal_id = x.deal_id AND l.action = ''supplier_no_answer''
                              AND l.input->>''rfq_id'' = x.id::text)', 'NOT aviation.rfq_unanswered(x.id)'],
        ['aviation.panel_agent_board()', 'NOT EXISTS (SELECT FROM audit_log l WHERE l.deal_id = d.id AND l.action = ''supplier_no_answer''
                                    AND l.input->>''rfq_id'' = r.id::text)', 'NOT aviation.rfq_unanswered(r.id)'],
        ['aviation.record_approval_send(bigint,text,text)', '    IF message_id IS NOT NULL AND recorded.message_type = ''customer_quote'' THEN',
         '    IF message_id IS NOT NULL AND recorded.message_type = ''supplier_chase'' THEN
        UPDATE rfqs SET last_follow_up_at = now() WHERE id = aviation.chase_rfq(recorded.id);
    END IF;
    IF message_id IS NOT NULL AND recorded.message_type = ''customer_quote'' THEN'],
        -- A reminder to another supplier does not replace the one that failed.
        ['aviation.panel_failed_sends(bigint)', 'g.message_type = a.message_type AND g.id > a.id)',
         'g.message_type = a.message_type AND g.id > a.id
                                AND aviation.chase_rfq(g.id) IS NOT DISTINCT FROM aviation.chase_rfq(a.id))'],
        ['aviation.record_supplier_suggestion(bigint,text,text,text,boolean)', 'IF contact_email = buyer_email OR EXISTS',
         'IF contact_email = buyer_email OR aviation.company_on_deal(target.id, company_name, contact_email) OR EXISTS'],
        ['aviation.agent_report(text,timestamp with time zone)', '''pending_approvals'', (SELECT count(*) FROM approvals WHERE status = ''pending'')',
         '''pending_approvals'', (SELECT count(*) FROM approvals WHERE status = ''pending'')
                + (SELECT count(*) FROM aviation.panel_agent_board() b WHERE b.pending_approvals = 0
                   AND (b.next_step LIKE ''You:%'' OR (b.next_step IS NULL AND b.status = ''needs_review'')))']
    ];
    i integer;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '073: % does not contain % exactly once', edits[i][1], edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;
