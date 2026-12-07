CREATE FUNCTION aviation.existing_customer_quote(target_deal bigint, quote_request_key text)
RETURNS TABLE (
    id bigint, deal_id bigint, version integer, status text, currency text,
    cost text, price text, margin text, supplier_quote_id bigint, exchange_rate_id bigint,
    margin_rule_id bigint, currency_places integer
)
LANGUAGE sql STABLE
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT q.id, q.deal_id, q.version, q.status, q.currency,
           q.cost::text, q.price::text, q.margin::text, q.supplier_quote_id,
           q.exchange_rate_id, q.margin_rule_id, scale(q.price)
    FROM customer_quotes q
    WHERE q.deal_id = target_deal AND q.request_key = quote_request_key;
$$;

REVOKE EXECUTE ON FUNCTION aviation.existing_customer_quote(bigint, text) FROM PUBLIC;
