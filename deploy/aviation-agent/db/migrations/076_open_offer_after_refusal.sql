-- Deal 16 (28 December 2026): the buyer refused OH, and the board told the operator to add a supplier or close the deal
-- while another supplier still had to complete an offer in NE, a condition the buyer was never asked about.
-- For 3 days after our follow-up left, the board now says the agent waits for that supplier; then the operator decides.
DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.panel_agent_board()', '''You: the buyer accepts '' ||',
         '(SELECT ''Agent: the buyer refused '' || array_to_string(bq.conditions, '' and '') || ''; waiting for the supplier to complete the ''
                        || upper(o.condition) || '' offer on RFQ '' || r.id || '' (asked '' || to_char(f.sent_at, ''FMDD Mon'') || '')''
                     FROM rfqs r JOIN supplier_quotes o ON o.rfq_id = r.id
                     JOIN supplier_reply_reviews v ON v.quote_id = o.id
                     JOIN approvals f ON f.gmail_draft_id = v.follow_up_draft_id AND f.message_type = ''supplier_follow_up''
                     WHERE r.deal_id = d.id AND r.status IN (''sent'', ''quoted'') AND f.sent_at > now() - interval ''3 days''
                       AND (o.valid_until IS NULL OR o.valid_until > now())
                       AND ''condition_not_accepted'' = ANY (o.review_reasons)
                       AND NOT EXISTS (SELECT FROM buyer_condition_questions b
                                       WHERE b.deal_id = d.id AND upper(o.condition) = ANY (b.conditions))
                     ORDER BY f.sent_at DESC LIMIT 1),
                    ''You: the buyer accepts '' ||']
    ];
    i integer;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '076: % does not contain % exactly once', edits[i][1], edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;
