-- Deal 16, 28 December 2026: the panel offered "Approve" on a quote that could not be approved and did not say why, and
-- the buyer's accepted conditions could no longer be recorded once offers had arrived.

-- Why approve_panel_buyer_quote refuses this draft; NULL when it can be approved. The first WHEN repeats that function's check.
CREATE FUNCTION aviation.panel_quote_block(target_quote bigint)
RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT CASE
        WHEN q.status = 'draft' AND q.request_key IS NOT NULL AND m.approved
            AND aviation.quote_margin_input(d.id, q.supplier_quote_id, q.currency, scale(q.price), q.exchange_rate_id) IS NOT NULL
            AND p.changed IS NOT TRUE THEN NULL
        WHEN p.changed THEN 'The supplier changed its price. The agent usually drafts a new version within 15 minutes.'
        WHEN upper(s.condition) <> upper(d.condition) AND NOT upper(s.condition) = ANY (d.alternate_conditions)
            THEN 'The supplier offers condition ' || upper(s.condition) || ', but the buyer asked for ' || upper(d.condition)
                || ' and has not accepted ' || upper(s.condition) || '. If the buyer did accept it, tick '
                || upper(s.condition) || ' under "Accepted conditions and urgency".'
        WHEN s.valid_until <= now() THEN 'The supplier offer expired on ' || to_char(s.valid_until, 'FMDD Mon YYYY') || '. Ask the supplier to renew it.'
        WHEN s.moq > d.qty THEN 'The supplier sells at least ' || s.moq || ', but the buyer asked for ' || d.qty || '.'
        WHEN NOT d.certs_required <@ s.certs_offered THEN 'The supplier does not offer every certificate the buyer requires ('
            || array_to_string(d.certs_required, ', ') || ').'
        WHEN s.confidence < 0.75 THEN 'The supplier offer still needs a check' || coalesce(': ' || nullif(replace(array_to_string(s.review_reasons, ', '), '_', ' '), ''), '') || '.'
        WHEN m.approved IS NOT TRUE THEN 'Its margin rule is no longer approved.'
        ELSE 'This version no longer matches its supplier offer or exchange rate. Price the offer again.' END
    FROM customer_quotes q JOIN deals d ON d.id = q.deal_id
    LEFT JOIN supplier_quotes s ON s.id = q.supplier_quote_id
    LEFT JOIN margin_rules m ON m.id = q.margin_rule_id
    CROSS JOIN LATERAL (SELECT aviation.offer_price_changed(q.supplier_quote_id, q.offer_price, q.offer_currency) AS changed) p
    WHERE q.id = target_quote;
$$;
REVOKE ALL ON FUNCTION aviation.panel_quote_block(bigint) FROM PUBLIC;

DO $migration$
DECLARE
    def text := pg_get_functiondef('aviation.set_panel_deal_terms(bigint,text[],boolean,text)'::regprocedure);
    old constant text := '''sourcing'', ''rfq_sent'')';
BEGIN
    IF array_length(string_to_array(def, old), 1) <> 2 THEN
        RAISE EXCEPTION '074: set_panel_deal_terms does not contain % exactly once', old;
    END IF;
    -- Offers in a newly accepted condition are released by the trigger of 068.
    EXECUTE replace(def, old, '''sourcing'', ''rfq_sent'', ''quotes_received'')');
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_quote_block(bigint) TO aviation_quote;
    END IF;
END
$migration$;
