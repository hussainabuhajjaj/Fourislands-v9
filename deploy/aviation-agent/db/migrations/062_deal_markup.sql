-- The operator may set one deal's markup (decided 16 December 2026); empty means the standard margin rule. The rule
-- still supplies currency, fees and minimum margin. 15% is the floor negotiation already uses.
ALTER TABLE aviation.deals ADD COLUMN margin_rate numeric CHECK (margin_rate >= 0.15 AND margin_rate < 1);

DO $migration$
DECLARE
    old constant text := '''margin_rate'', m.margin_rate::text';
    def text := pg_get_functiondef('aviation.quote_margin_input(bigint,bigint,text,integer,bigint)'::regprocedure);
BEGIN
    IF array_length(string_to_array(def, old), 1) <> 2 THEN
        RAISE EXCEPTION '062: quote_margin_input does not contain the margin rate exactly once';
    END IF;
    EXECUTE replace(def, old, '''margin_rate'', coalesce(d.margin_rate, m.margin_rate)::text');
END
$migration$;

CREATE FUNCTION aviation.panel_deal_markup(target_deal bigint)
RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT trim_scale(margin_rate * 100)::text FROM deals WHERE id = target_deal;
$$;

-- Returns the deal, plus the waiting buyer quote to price again at the new markup. Not a negotiated price: that one
-- answers the buyer's own offer.
CREATE FUNCTION aviation.set_deal_markup(target_deal bigint, percent numeric, reviewer text)
RETURNS TABLE (id bigint, quote_id bigint, supplier_quote_id bigint, currency text, currency_places integer, exchange_rate_id bigint)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
#variable_conflict use_column
DECLARE before numeric;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$' OR percent < 15 OR percent >= 100 THEN RETURN; END IF;
    SELECT d.margin_rate INTO before FROM deals d WHERE d.id = target_deal
        AND d.status IN ('new', 'needs_review', 'sourcing', 'rfq_sent', 'quotes_received', 'quoted') FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    UPDATE deals d SET margin_rate = percent / 100 WHERE d.id = target_deal;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (target_deal, reviewer, 'deal_markup_set', jsonb_build_object('percent', before * 100), jsonb_build_object('percent', percent));
    RETURN QUERY SELECT target_deal, q.id, q.supplier_quote_id, q.currency, scale(q.price), q.exchange_rate_id
    FROM (SELECT 1) one LEFT JOIN customer_quotes q ON q.deal_id = target_deal AND q.status = 'draft'
        AND q.export_approved_at IS NULL AND q.supplier_quote_id IS NOT NULL AND q.request_key NOT LIKE 'negotiation-%'
        AND NOT EXISTS (SELECT FROM customer_quotes n WHERE n.deal_id = q.deal_id AND n.version > q.version);
END
$$;

REVOKE ALL ON FUNCTION aviation.panel_deal_markup(bigint), aviation.set_deal_markup(bigint, numeric, text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_deal_markup(bigint), aviation.set_deal_markup(bigint, numeric, text) TO aviation_quote;
    END IF;
END
$$;
