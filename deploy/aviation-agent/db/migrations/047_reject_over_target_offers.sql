-- The agent decides when offers cannot work (decided 9 December 2026): once every new offer on a deal is above what
-- the buyer's target allows (target / 1.15, the 15% markup floor, same currency) and no RFQ is still waiting, it
-- rejects those offers (flag over_buyer_target, audited) and searches for more suppliers, at most 2 agent searches
-- per deal. Found suppliers still need the operator's approval before an RFQ exists. No email goes to the supplier.
-- An offer with no price, another currency or any price within the floor keeps the deal waiting on the operator.
DO $migration$
DECLARE
    rule constant text := $rule$
    WITH stuck AS (
        SELECT d.id, d.buyer_target_unit_price AS target FROM deals d
        WHERE d.status = 'quotes_received' AND d.buyer_target_unit_price IS NOT NULL
          AND NOT EXISTS (SELECT FROM customer_quotes cq WHERE cq.deal_id = d.id)
          AND NOT EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id AND (
                  (r.status = 'draft' AND r.sent_at IS NULL)
                  OR (r.status = 'sent' AND r.sent_at > now() - make_interval(days => greatest(quiet_days, 1))
                      AND NOT EXISTS (SELECT FROM supplier_quotes q WHERE q.rfq_id = r.id))))
          AND EXISTS (SELECT FROM rfqs r JOIN supplier_quotes q ON q.rfq_id = r.id
                      WHERE r.deal_id = d.id AND NOT 'over_buyer_target' = ANY (q.review_reasons))
          AND NOT EXISTS (SELECT FROM rfqs r JOIN supplier_quotes q ON q.rfq_id = r.id
                          WHERE r.deal_id = d.id AND NOT 'over_buyer_target' = ANY (q.review_reasons)
                            AND (q.price IS NULL OR q.currency IS DISTINCT FROM d.buyer_target_currency
                                 OR q.price <= floor(d.buyer_target_unit_price / 1.15 * 100) / 100))
        FOR UPDATE OF d SKIP LOCKED
    ), rejected AS (
        UPDATE supplier_quotes q SET review_reasons = array_append(q.review_reasons, 'over_buyer_target')
        FROM rfqs r JOIN stuck s ON s.id = r.deal_id
        WHERE q.rfq_id = r.id AND NOT 'over_buyer_target' = ANY (q.review_reasons)
        RETURNING r.deal_id, q.id, q.price, q.currency, s.target
    ), searched AS (
        INSERT INTO supplier_searches (deal_id, requested_by)
        SELECT s.id, 'agent:supplier_finder' FROM stuck s
        WHERE (SELECT count(*) FROM supplier_searches x
               WHERE x.deal_id = s.id AND x.requested_by = 'agent:supplier_finder') < 2
        ON CONFLICT DO NOTHING
        RETURNING supplier_searches.deal_id, supplier_searches.id
    )
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    SELECT x.deal_id, 'agent:supplier_finder', 'supplier_offer_rejected', jsonb_build_object('quote_id', x.id),
        jsonb_build_object('price', x.price, 'currency', x.currency, 'buyer_target', x.target, 'reason', 'over_buyer_target')
    FROM rejected x
    UNION ALL
    SELECT x.deal_id, 'agent:supplier_finder', 'supplier_search_requested', NULL, jsonb_build_object('search_id', x.id)
    FROM searched x;

    RETURN QUERY$rule$;
    edits constant text[][] := ARRAY[
        ['aviation.claim_supplier_searches(integer,integer)', '
    RETURN QUERY', rule],
        ['aviation.record_supplier_suggestion(bigint,text,text,text)',
         'status IN (''needs_review'', ''sourcing'', ''rfq_sent'') FOR UPDATE',
         'status IN (''needs_review'', ''sourcing'', ''rfq_sent'', ''quotes_received'') FOR UPDATE'],
        ['aviation.request_supplier_search(bigint,text)',
         'status IN (''needs_review'', ''sourcing'', ''rfq_sent'')',
         'status IN (''needs_review'', ''sourcing'', ''rfq_sent'', ''quotes_received'')']
    ];
    i integer;
    fn regprocedure;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        fn := edits[i][1]::regprocedure;
        def := pg_get_functiondef(fn);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '047: % does not contain % exactly once', fn, edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;
