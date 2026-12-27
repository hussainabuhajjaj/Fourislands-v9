-- A buyer quote keeps the supplier price it was calculated from (decided 27 December 2026). When the supplier changes
-- that price, by a correction or a newer offer, the old version can no longer be approved and the agent drafts a new one
-- at the new cost, which again waits for the operator. An older offer the supplier replaced is never priced.
ALTER TABLE aviation.customer_quotes ADD COLUMN offer_price numeric, ADD COLUMN offer_currency text;
UPDATE aviation.customer_quotes q SET offer_price = s.price, offer_currency = s.currency
FROM aviation.supplier_quotes s WHERE s.id = q.supplier_quote_id;

CREATE FUNCTION aviation.keep_offer_price()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
BEGIN
    SELECT s.price, s.currency INTO NEW.offer_price, NEW.offer_currency FROM supplier_quotes s WHERE s.id = NEW.supplier_quote_id;
    RETURN NEW;
END
$$;
CREATE TRIGGER customer_quotes_keep_offer_price BEFORE INSERT ON aviation.customer_quotes
    FOR EACH ROW WHEN (NEW.offer_price IS NULL AND NEW.supplier_quote_id IS NOT NULL) EXECUTE FUNCTION aviation.keep_offer_price();

-- Whether the supplier's latest price for this offer differs from the given one. A newer offer in another stated
-- condition is an alternative, not a replacement.
CREATE FUNCTION aviation.offer_price_changed(target_offer bigint, known_price numeric, known_currency text)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT (n.price, n.currency) IS DISTINCT FROM (known_price, known_currency)
    FROM supplier_quotes o JOIN supplier_quotes n ON n.rfq_id = o.rfq_id AND n.id >= o.id
    WHERE o.id = target_offer AND (n.id = o.id OR (n.price IS NOT NULL
        AND (n.condition IS NULL OR upper(n.condition) IS NOT DISTINCT FROM upper(o.condition))))
    ORDER BY n.id DESC LIMIT 1;
$$;
REVOKE ALL ON FUNCTION aviation.keep_offer_price(), aviation.offer_price_changed(bigint, numeric, text) FROM PUBLIC;

DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.approve_panel_buyer_quote(bigint,bigint,text)', 'scale(candidate.price),candidate.exchange_rate_id) IS NULL THEN',
         'scale(candidate.price),candidate.exchange_rate_id) IS NULL
        OR aviation.offer_price_changed(candidate.supplier_quote_id,candidate.offer_price,candidate.offer_currency) THEN'],
        -- A negotiated version keeps the cost, and so the supplier price, of the version it is based on.
        ['aviation.propose_negotiation(bigint,bigint,numeric,text)', 'currency, margin_rule_id, exchange_rate_id)',
         'currency, margin_rule_id, exchange_rate_id, offer_price, offer_currency)'],
        ['aviation.propose_negotiation(bigint,bigint,numeric,text)', 'base.margin_rule_id, base.exchange_rate_id',
         'base.margin_rule_id, base.exchange_rate_id, base.offer_price, base.offer_currency'],
        ['aviation.panel_agent_board()', 'q.exchange_rate_id) IS NULL AS outdated',
         'q.exchange_rate_id) IS NULL OR (q.export_approved_at IS NULL
                AND aviation.offer_price_changed(q.supplier_quote_id, q.offer_price, q.offer_currency)) IS TRUE AS outdated'],
        -- A new version only replaces a waiting draft the agent can price alike: not negotiated, no exchange rate.
        ['aviation.claim_auto_buyer_quotes(integer)', 'NOT EXISTS (SELECT FROM customer_quotes cq WHERE cq.deal_id = d.id)',
         'NOT EXISTS (SELECT FROM customer_quotes cq WHERE cq.deal_id = d.id
                AND (cq.status <> ''draft'' OR cq.export_approved_at IS NOT NULL
                    OR (NOT EXISTS (SELECT FROM customer_quotes n WHERE n.deal_id = d.id AND n.version > cq.version)
                        AND (cq.request_key IS NULL OR cq.request_key LIKE ''negotiation-%'' OR cq.exchange_rate_id IS NOT NULL
                            OR aviation.offer_price_changed(cq.supplier_quote_id, cq.offer_price, cq.offer_currency) IS NOT TRUE))))
          AND NOT aviation.offer_price_changed(q.id, q.price, q.currency)'],
        ['aviation.claim_auto_buyer_quotes(integer)', 'ORDER BY d.id, q.price, q.id', 'ORDER BY d.id, q.price, q.id DESC'],
        ['aviation.claim_auto_buyer_quotes(integer)', 'SET auto_quote_claimed_at = now()', 'SET auto_quote_claimed_at = now(), auto_quote_result = NULL'],
        ['aviation.claim_auto_buyer_quotes(integer)', 'AND q.auto_quote_result IS NULL', 'AND coalesce(q.auto_quote_result, ''drafted'') = ''drafted'''],
        -- A new version needs its own key, or Laravel answers with the version stored under the old one.
        ['aviation.claim_auto_buyer_quotes(integer)', '''auto-offer-'' || c.id', '''auto-offer-'' || c.id || coalesce((SELECT ''-v'' || max(n.version) + 1
        FROM customer_quotes n WHERE n.deal_id = c.deal), '''')']
    ];
    i integer;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '070: % does not contain % exactly once', edits[i][1], edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;
