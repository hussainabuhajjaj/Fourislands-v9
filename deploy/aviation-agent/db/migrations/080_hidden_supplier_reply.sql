-- Deal 28 (29 December 2026): a supplier's reply the agent could not handle was the board's next step only while it was the
-- deal's last action. The buyer's answer on another question hid it, and 3 days later its RFQ would count as "no answer" (063).
-- The board now names such a supplier for those 3 days, until a newer reply, a drafted answer or a closed RFQ.
-- shortcut: an answer sent by hand from Gmail is not noticed, the step then ends after the 3 days.
DO $migration$
DECLARE
    fn constant regprocedure := 'aviation.panel_agent_board()';
    edits constant text[][] := ARRAY[
        ['THEN ''You: check the flagged message (last action)''',
         'THEN ''You: check the flagged message (last action)''
            WHEN d.status IN (''rfq_sent'', ''quotes_received'') AND ur.step IS NOT NULL THEN ur.step'],
        ['    CROSS JOIN LATERAL (SELECT count(*) AS waiting',
         '    LEFT JOIN LATERAL (
        SELECT ''You: check the reply from '' || s.company || '' on RFQ '' || r.id || '' ('' || to_char(v.reviewed_at, ''FMDD Mon'') || '')'' AS step
        FROM supplier_reply_reviews v JOIN rfqs r ON r.id = v.rfq_id JOIN contacts s ON s.id = r.supplier_id
        WHERE r.deal_id = d.id AND r.status IN (''sent'', ''quoted'') AND v.outcome = ''needs_review'' AND v.follow_up_draft_id IS NULL
          AND v.reviewed_at > now() - interval ''3 days'' AND NOT aviation.rfq_unanswered(r.id)
          AND NOT EXISTS (SELECT FROM supplier_reply_reviews n WHERE n.rfq_id = v.rfq_id AND n.reviewed_at > v.reviewed_at)
        ORDER BY v.reviewed_at LIMIT 1
    ) ur ON true
    CROSS JOIN LATERAL (SELECT count(*) AS waiting']
    ];
    i integer;
    def text := pg_get_functiondef(fn);
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        IF array_length(string_to_array(def, edits[i][1]), 1) <> 2 THEN
            RAISE EXCEPTION '080: % does not contain % exactly once', fn, edits[i][1];
        END IF;
        def := replace(def, edits[i][1], edits[i][2]);
    END LOOP;
    EXECUTE def;
END
$migration$;
