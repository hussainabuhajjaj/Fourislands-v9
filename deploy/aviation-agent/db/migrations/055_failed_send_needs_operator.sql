-- 054 is withdrawn (14 December 2026): the "supplier reply" on deal 16 was the supplier's advert, so mail from a
-- supplier's address is no proof our RFQ reached them. What deal 16 needed was to show the operator that both RFQs
-- failed to send (recipient not on the allowlist): the board now asks the operator, and the timeline gives the reason.
DO $migration$
DECLARE
    rule_start constant text := '
    -- 054: the supplier wrote, so our RFQ reached them.';
    rule_end constant text := '            AND EXISTS (SELECT FROM rfqs r WHERE r.deal_id = found_deal AND r.sent_at IS NOT NULL);
    END IF;
';
    edits constant text[][] := ARRAY[
        ['aviation.panel_agent_board()', '            WHEN c.email LIKE ''%@email-needed.invalid''',
         '            WHEN EXISTS (SELECT FROM approvals f WHERE f.deal_id = d.id AND f.send_error IS NOT NULL
                         AND NOT EXISTS (SELECT FROM approvals g WHERE g.deal_id = f.deal_id
                                         AND g.message_type = f.message_type AND g.id > f.id))
                THEN ''You: an email could not be sent; the timeline says why''
            WHEN c.email LIKE ''%@email-needed.invalid'''],
        ['aviation.panel_deal_timeline(bigint,text,integer)', '                ELSE a.actor END,',
         '                WHEN a.action = ''message_send_failed'' THEN a.actor || '' · '' || coalesce(a.output->>''error'', ''no reason given'')
                ELSE a.actor END,']
    ];
    i integer;
    fn regprocedure;
    def text := pg_get_functiondef('aviation.link_mailbox_message(text,text,text,text,timestamptz)'::regprocedure);
BEGIN
    IF array_length(string_to_array(def, rule_start), 1) <> 2 OR array_length(string_to_array(def, rule_end), 1) <> 2 THEN
        RAISE EXCEPTION '055: the 054 rule is not in link_mailbox_message exactly once';
    END IF;
    EXECUTE split_part(def, rule_start, 1) || split_part(def, rule_end, 2);
    FOR i IN 1 .. array_length(edits, 1) LOOP
        fn := edits[i][1]::regprocedure;
        def := pg_get_functiondef(fn);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '055: % does not contain % exactly once', fn, edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;
