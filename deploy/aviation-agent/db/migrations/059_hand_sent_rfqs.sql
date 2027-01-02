-- RFQs the operator sends by hand from Gmail were unknown to the agents: deal 16's suppliers got the same RFQ twice, by
-- hand and through Retry send. The mailbox agent now reads Sent mail: our subject ("RFQ 30 - MS21140U0502") to that
-- RFQ's supplier marks the RFQ sent, and the sender never sends an RFQ that is already sent.
CREATE FUNCTION aviation.record_sent_rfq(message_id text, recipients text[], subject text, sent timestamptz)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    found_rfq bigint;
    found_deal bigint;
BEGIN
    IF message_id IS NULL OR message_id !~ '^[A-Za-z0-9_-]{1,128}$' THEN RETURN NULL; END IF;
    subject := upper(coalesce(subject, ''));
    UPDATE rfqs x SET status = 'sent', sent_at = least(coalesce(sent, now()), now())
    FROM deals d, parts p, contacts s
    WHERE x.id = substring(subject FROM '\mRFQ ([0-9]{1,15}) - ')::bigint AND x.status = 'draft' AND x.sent_at IS NULL
      AND d.id = x.deal_id AND d.status NOT IN ('delivered', 'lost', 'cancelled')
      AND p.id = d.part_id AND position(upper(p.part_number) IN regexp_replace(subject, '[[:space:]-]', '', 'g')) > 0
      AND s.id = x.supplier_id AND EXISTS (SELECT FROM unnest(recipients) a
          WHERE lower(a) = s.email OR company_domain(a) = company_domain(s.email))
      -- The sender agent is sending this one right now and records it itself.
      AND NOT EXISTS (SELECT FROM approvals a WHERE a.gmail_draft_id = x.gmail_draft_id AND a.status = 'approved'
          AND a.send_claimed_at > now() - interval '15 minutes' AND a.sent_at IS NULL AND a.send_error IS NULL)
    RETURNING x.id, x.deal_id INTO found_rfq, found_deal;
    IF found_rfq IS NULL THEN RETURN NULL; END IF;
    UPDATE deals SET status = 'rfq_sent' WHERE id = found_deal AND status = 'sourcing';
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (found_deal, 'agent:mailbox', 'supplier_rfq_sent', jsonb_build_object('rfq_id', found_rfq, 'gmail_id', message_id),
        jsonb_build_object('how', 'sent by hand from Gmail'));
    RETURN found_rfq;
END
$$;

DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.claim_approved_sends(integer)', 'x.sent_at IS NULL AND x.send_error IS NULL',
         'x.sent_at IS NULL AND x.send_error IS NULL
          AND NOT EXISTS (SELECT FROM rfqs r WHERE r.gmail_draft_id = x.gmail_draft_id AND r.sent_at IS NOT NULL)'],
        -- Recording a send is bookkeeping: it must not hide a message the operator still has to check.
        ['aviation.panel_agent_board()', 'WHEN a.action ~ ''needs_review''',
         'WHEN (SELECT l.action FROM audit_log l WHERE l.deal_id = d.id AND l.action NOT IN (''supplier_rfq_sent'', ''deal_status_changed'')
                  ORDER BY l.occurred_at DESC, l.id DESC LIMIT 1) ~ ''needs_review''']
    ];
    i integer;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '059: % does not contain % exactly once', edits[i][1], edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;

REVOKE ALL ON FUNCTION aviation.record_sent_rfq(text, text[], text, timestamptz) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_intake') THEN
        GRANT EXECUTE ON FUNCTION aviation.record_sent_rfq(text, text[], text, timestamptz) TO aviation_intake;
    END IF;
END
$$;
