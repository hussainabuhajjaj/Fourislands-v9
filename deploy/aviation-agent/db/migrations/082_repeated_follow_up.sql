-- Deal 16 (31 December 2026): AvioDirect sent the same offer three times and got the same questions three times, twice within
-- 10 minutes, while the board said the agent was waiting for the supplier. An offer repeated at the same price with the same
-- points open now gets no second follow-up, and the board sends it to the operator for 3 days, like an offer that may be a
-- repair or exchange. A new price or a settled point is still followed up.
CREATE FUNCTION aviation.offer_repeated(target_quote bigint)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT EXISTS (SELECT FROM supplier_quotes q JOIN supplier_quotes y ON y.rfq_id = q.rfq_id AND y.id < q.id
        JOIN supplier_reply_reviews v ON v.quote_id = y.id AND v.follow_up_draft_id IS NOT NULL
        WHERE q.id = target_quote AND cardinality(q.review_reasons) > 0
          AND y.review_reasons @> q.review_reasons AND y.review_reasons <@ q.review_reasons
          AND (y.price, y.currency, y.condition) IS NOT DISTINCT FROM (q.price, q.currency, q.condition));
$$;

REVOKE ALL ON FUNCTION aviation.offer_repeated(bigint) FROM PUBLIC;

DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.claim_supplier_follow_ups(integer)', '''quote_needs_review'') AND q.id IS NOT NULL)',
         '''quote_needs_review'') AND q.id IS NOT NULL AND NOT aviation.offer_repeated(q.id))'],
        ['aviation.panel_agent_board()', 'v.outcome = ''needs_review'' AND v.follow_up_draft_id IS NULL',
         '(v.outcome = ''needs_review'' AND v.follow_up_draft_id IS NULL OR v.outcome = ''quote_needs_review'' AND (aviation.offer_repeated(v.quote_id)
               OR EXISTS (SELECT FROM supplier_quotes o WHERE o.id = v.quote_id AND o.supplier_note LIKE ''May be a repair or exchange offer%'')))']
    ];
    i integer;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '082: % does not contain % exactly once', edits[i][1], edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;
