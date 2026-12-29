-- Mistakes the deal manager found on 28 December 2026 (evening check):
-- 1. The report counted an RFQ as answered only once its status changed; an offer or reply held for review keeps it 'sent'
--    (deal 16: AvioDirect's offer was listed next to "answered 0"), and its supplier counted as silent after 3 days.
-- 2. A blocked quote still advised to tick a condition the buyer had refused (deal 16, OH).
-- 3. A flagged message showed neither its sender nor the reason (deals 16 and 28).
-- 4. Without the buyer's email the board said "already sourcing" after the search had found nobody (deals 29 and 39).
-- 5. (29 December) After a refused condition the board skipped a newer offer in the condition the buyer asked for (deal 16: AR).
CREATE FUNCTION aviation.rfq_replied(target_rfq bigint)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT EXISTS (SELECT FROM rfqs r WHERE r.id = target_rfq AND r.status NOT IN ('draft', 'sent'))
        OR EXISTS (SELECT FROM supplier_quotes q WHERE q.rfq_id = target_rfq)
        OR EXISTS (SELECT FROM supplier_reply_reviews v WHERE v.rfq_id = target_rfq);
$$;

CREATE FUNCTION aviation.review_note(output jsonb)
RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = pg_catalog
AS $$
    SELECT coalesce(nullif(btrim(output->>'note'), ''), output->>'error', output->>'reason',
        (SELECT string_agg(replace(x, '_', ' '), ', ') FROM jsonb_array_elements_text(
            CASE WHEN jsonb_typeof(output->'review_reasons') = 'array' THEN output->'review_reasons' END) x));
$$;

REVOKE ALL ON FUNCTION aviation.rfq_replied(bigint), aviation.review_note(jsonb) FROM PUBLIC;

DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.agent_report(text,timestamp with time zone)', 'FROM sent_rfqs r WHERE r.status <> ''sent''',
         'FROM sent_rfqs r WHERE aviation.rfq_replied(r.id)'],
        ['aviation.agent_report(text,timestamp with time zone)', 'WHERE r.status = ''sent'' AND r.sent_at < upper(w.r) - interval ''3 days''',
         'WHERE r.status = ''sent'' AND NOT aviation.rfq_replied(r.id) AND r.sent_at < upper(w.r) - interval ''3 days'''],
        ['aviation.agent_report(text,timestamp with time zone)', 'coalesce(l.output->>''note'', l.output->>''error'', l.output->>''reason'', l.input->>''note'', '''')',
         'coalesce(aviation.review_note(l.output), l.input->>''note'', '''')'],
        ['aviation.panel_deal_timeline(bigint,text,integer)', '                ELSE a.actor END,',
         '                WHEN a.action ~ ''needs_review'' THEN concat_ws('' · '', a.actor, nullif(a.input->>''sender'', ''''), aviation.review_note(a.output))
                ELSE a.actor END,'],
        ['aviation.panel_quote_block(bigint)', '        WHEN upper(s.condition) <> upper(d.condition) AND NOT upper(s.condition) = ANY (d.alternate_conditions)',
         '        WHEN upper(s.condition) <> upper(d.condition) AND NOT upper(s.condition) = ANY (d.alternate_conditions)
            AND (SELECT b.answer FROM buyer_condition_questions b WHERE b.deal_id = d.id AND upper(s.condition) = ANY (b.conditions)
                 ORDER BY b.id DESC LIMIT 1) = ''no''
            THEN ''The buyer asked for '' || upper(d.condition) || '' and refused condition '' || upper(s.condition) || '', so this version cannot be used.''
        WHEN upper(s.condition) <> upper(d.condition) AND NOT upper(s.condition) = ANY (d.alternate_conditions)'],
        ['aviation.panel_agent_board()', '''You: add the buyer''''s email from StockMarket (the agent is already sourcing)''',
         '''You: add the buyer''''s email from StockMarket ('' || coalesce(CASE WHEN d.status IN (''needs_review'', ''sourcing'') THEN coalesce(
                    ''the agent found no supplier; searching again on '' || to_char(aviation.next_supplier_search(d.id, 3), ''FMDD Mon''),
                    ''the agent found no supplier; closing the deal as lost on '' || to_char(aviation.unsourced_close_at(d.id), ''FMDD Mon'')) END,
                    ''the agent is already sourcing'') || '')'''],
        ['aviation.panel_agent_board()', '''condition_not_accepted'' = ANY (o.review_reasons)', 'cardinality(o.review_reasons) > 0'],
        ['aviation.panel_agent_board()', 'upper(o.condition) || '' offer on RFQ ''', 'coalesce(upper(o.condition) || '' '', '''') || ''offer on RFQ ''']
    ];
    i integer;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '077: % does not contain % exactly once', edits[i][1], edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;
