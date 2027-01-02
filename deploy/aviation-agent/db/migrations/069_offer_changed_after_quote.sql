-- Deal 16 (27 December 2026): the supplier corrected its offer to OH after the agent had drafted the buyer quote for AR.
-- The quote was rightly refused at approval, but the board still asked for it and the buyer was never asked (068 covers
-- rfq_sent only). Deals whose offers all lost their match are now asked about too, and the board says what is going on.
-- The draft quote stays: once the buyer accepts the condition it can be approved again.
DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.claim_buyer_condition_questions(integer)', 'WHERE d.status = ''rfq_sent'' AND',
         'WHERE d.status IN (''rfq_sent'', ''quotes_received'')
          -- Not while another offer can be quoted, or once a quote was approved.
          AND NOT EXISTS (SELECT FROM rfqs y JOIN supplier_quotes z ON z.rfq_id = y.id
                          WHERE y.deal_id = d.id AND z.review_reasons <@ ''{over_buyer_target}'')
          AND NOT EXISTS (SELECT FROM customer_quotes cq WHERE cq.deal_id = d.id
                          AND (cq.export_approved_at IS NOT NULL OR cq.status <> ''draft''))
          AND'],
        ['aviation.next_supplier_search(bigint,integer)', '((d.status = ''rfq_sent''', '((d.status IN (''rfq_sent'', ''quotes_received'')'],
        ['aviation.claim_supplier_searches(integer,integer)', 'd.status IN (''needs_review'', ''sourcing'', ''rfq_sent'') AND aviation.next_supplier_search',
         'd.status IN (''needs_review'', ''sourcing'', ''rfq_sent'', ''quotes_received'') AND aviation.next_supplier_search'],
        ['aviation.panel_agent_board()', 'upper(s.condition) AS offered FROM customer_quotes q',
         'upper(s.condition) AS offered,
            -- The same check as approving it (021).
            q.export_approved_at IS NULL AND q.supplier_quote_id IS NOT NULL AND aviation.quote_margin_input(
                d.id, q.supplier_quote_id, q.currency, scale(q.price), q.exchange_rate_id) IS NULL AS outdated
        FROM customer_quotes q'],
        ['aviation.panel_agent_board()', 'AND cq.id IS NOT NULL THEN CASE', 'AND cq.id IS NOT NULL AND NOT cq.outdated THEN CASE'],
        ['aviation.panel_agent_board()', 'b.asked_at IS NOT NULL ORDER BY b.id DESC', 'b.asked_at IS NOT NULL
            AND NOT EXISTS (SELECT FROM rfqs y JOIN supplier_quotes z ON z.rfq_id = y.id
                            WHERE y.deal_id = d.id AND z.review_reasons <@ ''{over_buyer_target}'')
        ORDER BY b.id DESC'],
        ['aviation.panel_agent_board()', 'WHEN d.status = ''rfq_sent'' AND bq.answer IS NULL', 'WHEN d.status IN (''rfq_sent'', ''quotes_received'') AND bq.answer IS NULL'],
        ['aviation.panel_agent_board()', 'WHEN d.status = ''rfq_sent'' AND bq.answer = ''no''', 'WHEN d.status IN (''rfq_sent'', ''quotes_received'') AND bq.answer = ''no'''],
        ['aviation.panel_agent_board()', '            WHEN d.status = ''rfq_sent''
                AND NOT EXISTS (SELECT FROM rfqs r', '            WHEN cq.outdated
                THEN ''You: buyer quote V'' || cq.version || '' no longer matches its supplier offer; check the offer''
            WHEN d.status = ''rfq_sent''
                AND NOT EXISTS (SELECT FROM rfqs r']
    ];
    i integer;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '069: % does not contain % exactly once', edits[i][1], edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;
