-- A reply that keeps our subject ("RFQ 31 - MS21140U0502") and comes from that RFQ's supplier, or a colleague at its
-- company, answers that RFQ: it is linked to the RFQ's deal. An RFQ the agents had not sent (sent by hand from Gmail)
-- is marked sent, so the reply reader takes the mail and Retry send no longer offers a duplicate. Unlike 054, mail
-- without our RFQ number and part (an advert) proves nothing and changes nothing.
DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['
    sender_company text;
', '
    sender_company text;
    named_rfq bigint;
    named_deal bigint;
'],
        ['
    IF found_deal IS NULL THEN
        SELECT array_agg(DISTINCT d.id) INTO candidates FROM deals d
        LEFT JOIN rfqs', '
    -- 058: our own RFQ subject, answered by that supplier.
    SELECT x.id, x.deal_id INTO named_rfq, named_deal FROM rfqs x
    JOIN deals d ON d.id = x.deal_id AND d.status NOT IN (''delivered'', ''lost'', ''cancelled'')
    JOIN parts p ON p.id = d.part_id
    JOIN contacts s ON s.id = x.supplier_id AND s.type = ''supplier''
    WHERE x.id = substring(subject FROM ''\mRFQ ([0-9]{1,15}) - '')::bigint
      AND position(upper(p.part_number) IN regexp_replace(subject, ''[[:space:]-]'', '''', ''g'')) > 0
      AND (s.email = sender OR company_domain(s.email) = sender_company);
    IF named_rfq IS NOT NULL THEN
        found_deal := named_deal;
        UPDATE rfqs x SET status = ''sent'', sent_at = least(coalesce(received, now()), now())
        WHERE x.id = named_rfq AND x.status = ''draft'' AND x.sent_at IS NULL;
        IF FOUND THEN
            UPDATE deals d SET status = ''rfq_sent'' WHERE d.id = named_deal AND d.status = ''sourcing'';
            INSERT INTO audit_log (deal_id, actor, action, input, output)
            VALUES (named_deal, ''agent:mailbox'', ''supplier_rfq_sent'',
                jsonb_build_object(''rfq_id'', named_rfq, ''gmail_id'', message_id),
                jsonb_build_object(''how'', ''the supplier answered it; it was not sent by the agents''));
        END IF;
    END IF;

    IF found_deal IS NULL THEN
        SELECT array_agg(DISTINCT d.id) INTO candidates FROM deals d
        LEFT JOIN rfqs']
    ];
    i integer;
    def text := pg_get_functiondef('aviation.link_mailbox_message(text,text,text,text,timestamptz)'::regprocedure);
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        IF array_length(string_to_array(def, edits[i][1]), 1) <> 2 THEN
            RAISE EXCEPTION '058: link_mailbox_message does not contain % exactly once', edits[i][1];
        END IF;
        def := replace(def, edits[i][1], edits[i][2]);
    END LOOP;
    EXECUTE def;
END
$migration$;
