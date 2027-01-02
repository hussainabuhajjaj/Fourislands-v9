-- A supplier who writes to us about a deal has had our RFQ (decided 14 December 2026). An RFQ draft sent by hand
-- from Gmail, or a request made outside the agents, left the RFQ unsent and the deal in sourcing, where the reply
-- reader never looks (deal 16). When mail from that supplier's own address is linked to the deal, its unsent RFQ
-- is marked sent and the deal moves to rfq_sent, so the reader acts on the reply. An RFQ the sender agent may
-- still send (approval pending, or approved and neither sent nor failed) is left alone.
DO $migration$
DECLARE
    anchor constant text := '
    -- Records the link once;';
    rule constant text := '
    -- 054: the supplier wrote, so our RFQ reached them.
    IF found_kind = ''supplier'' AND found_deal IS NOT NULL THEN
        WITH reached AS (
            UPDATE rfqs r SET status = ''sent'', sent_at = coalesce(received, now())
            FROM contacts s
            WHERE s.id = r.supplier_id AND s.email = sender AND r.deal_id = found_deal
              AND r.status = ''draft'' AND r.sent_at IS NULL
              AND NOT EXISTS (SELECT FROM approvals a WHERE a.gmail_draft_id = r.gmail_draft_id
                              AND (a.status = ''pending'' OR (a.status = ''approved'' AND a.sent_at IS NULL AND a.send_error IS NULL)))
            RETURNING r.id
        )
        INSERT INTO audit_log (deal_id, actor, action, input, output)
        SELECT found_deal, ''agent:mailbox'', ''supplier_rfq_sent'', jsonb_build_object(''gmail_id'', message_id),
            jsonb_build_object(''rfq_id'', x.id, ''how'', ''supplier replied; RFQ was not sent by the agents'')
        FROM reached x;
        UPDATE deals SET status = ''rfq_sent'' WHERE id = found_deal AND status = ''sourcing''
            AND EXISTS (SELECT FROM rfqs r WHERE r.deal_id = found_deal AND r.sent_at IS NOT NULL);
    END IF;
' || anchor;
    def text := pg_get_functiondef('aviation.link_mailbox_message(text,text,text,text,timestamptz)'::regprocedure);
BEGIN
    IF array_length(string_to_array(def, anchor), 1) <> 2 THEN
        RAISE EXCEPTION '054: link_mailbox_message does not contain the record step exactly once';
    END IF;
    EXECUTE replace(def, anchor, rule);
END
$migration$;
