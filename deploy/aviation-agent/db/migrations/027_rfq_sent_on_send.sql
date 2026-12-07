-- A supplier RFQ whose email went out is sent: follow-ups and quote intake need status 'sent' with sent_at.
CREATE OR REPLACE FUNCTION aviation.record_approval_send(target_approval bigint, message_id text, failure text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE recorded approvals%ROWTYPE;
DECLARE sent_rfq bigint;
BEGIN
    IF (message_id IS NULL) = (failure IS NULL)
       OR (message_id IS NOT NULL AND message_id !~ '^[A-Za-z0-9_-]{1,128}$') THEN RETURN NULL; END IF;
    UPDATE approvals SET sent_at = CASE WHEN message_id IS NULL THEN NULL ELSE now() END,
        gmail_message_id = message_id, send_error = left(failure, 300)
    WHERE id = target_approval AND send_claimed_at IS NOT NULL AND sent_at IS NULL AND send_error IS NULL
    RETURNING * INTO recorded;
    IF NOT FOUND THEN RETURN NULL; END IF;
    INSERT INTO audit_log(deal_id, actor, action, output)
    VALUES (recorded.deal_id, 'agent:sender', CASE WHEN message_id IS NULL THEN 'message_send_failed' ELSE 'message_sent' END,
        jsonb_build_object('approval_id', recorded.id, 'message_type', recorded.message_type,
            'gmail_message_id', message_id, 'error', left(failure, 300)));
    IF message_id IS NOT NULL AND recorded.message_type = 'supplier_rfq' THEN
        UPDATE rfqs SET status = 'sent', sent_at = now()
        WHERE gmail_draft_id = recorded.gmail_draft_id AND deal_id = recorded.deal_id
          AND status = 'draft' AND sent_at IS NULL
        RETURNING id INTO sent_rfq;
        IF sent_rfq IS NOT NULL THEN
            UPDATE deals SET status = 'rfq_sent' WHERE id = recorded.deal_id AND status = 'sourcing';
            INSERT INTO audit_log(deal_id, actor, action, input)
            VALUES (recorded.deal_id, 'agent:sender', 'supplier_rfq_sent',
                jsonb_build_object('rfq_id', sent_rfq, 'gmail_message_id', message_id));
        END IF;
    END IF;
    RETURN recorded.id;
END
$$;
REVOKE ALL ON FUNCTION aviation.record_approval_send(bigint, text, text) FROM PUBLIC;
