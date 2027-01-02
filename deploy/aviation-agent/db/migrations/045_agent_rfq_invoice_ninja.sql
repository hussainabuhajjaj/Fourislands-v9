-- Every RFQ the agent drafts is first created in Invoice Ninja, and its PDF goes with the email (decided 7 December 2026).
-- Two panel-only limits are lifted for the agent's RFQs:
-- * the deal may already be in rfq_sent or quotes_received (suppliers added after the first RFQs, 041);
-- * a supplier the operator approved (the agent claimed its RFQ, draft_claimed_at) needs no listing that shows
--   enough quantity: agent-found suppliers are approved with "ask in RFQ".
-- Each function keeps its live body with only these checks changed; every edit must match exactly once.
DO $migration$
DECLARE
    open_states constant text := '(''sourcing'',''rfq_sent'',''quotes_received'')';
    edits constant text[][] := ARRAY[
        ['aviation.lock_panel_rfq_registration(bigint,bigint)',
         'status=''sourcing'' FOR UPDATE', 'status IN ' || open_states || ' FOR UPDATE'],
        ['aviation.lock_panel_rfq_registration(bigint,bigint)',
         'IF NOT EXISTS (SELECT FROM aviation.panel_supplier_listings(target_deal) l',
         'IF supplier.draft_claimed_at IS NULL AND NOT EXISTS (SELECT FROM aviation.panel_supplier_listings(target_deal) l'],
        ['aviation.panel_rfq_vendor(bigint,bigint,text)',
         'status=''sourcing'' FOR UPDATE', 'status IN ' || open_states || ' FOR UPDATE'],
        ['aviation.panel_rfq_vendor(bigint,bigint,text)',
         'l.condition_matches AND l.quantity_covers)',
         'l.condition_matches AND l.quantity_covers) AND rfq.draft_claimed_at IS NULL'],
        ['aviation.claim_supplier_rfq_export(bigint)',
         'd.status = ''sourcing''', 'd.status IN ' || open_states]
    ];
    i integer;
    fn regprocedure;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        fn := edits[i][1]::regprocedure;
        def := pg_get_functiondef(fn);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '045: % does not contain % exactly once', fn, edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;
