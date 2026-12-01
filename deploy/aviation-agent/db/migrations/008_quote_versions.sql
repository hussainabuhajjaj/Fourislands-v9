ALTER TABLE aviation.customer_quotes
    ADD COLUMN request_key text CHECK (length(request_key) BETWEEN 1 AND 128),
    ADD COLUMN supplier_quote_id bigint REFERENCES aviation.supplier_quotes,
    ADD CONSTRAINT customer_quotes_request_unique UNIQUE (deal_id, request_key);

CREATE FUNCTION aviation.record_customer_quote(
    target_deal bigint, selected_supplier_quote bigint, quote_request_key text, calculation jsonb
) RETURNS aviation.customer_quotes
LANGUAGE plpgsql
SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    current_deal deals%ROWTYPE;
    stored customer_quotes%ROWTYPE;
    next_version integer;
    currency_code text := calculation->>'currency';
    selected_rule bigint := (calculation->>'rule_id')::bigint;
    selected_rate bigint := (calculation->>'exchange_rate_id')::bigint;
    quote_cost numeric := (calculation->>'cost')::numeric;
    quote_price numeric := (calculation->>'price')::numeric;
    quote_margin numeric := (calculation->>'margin')::numeric;
BEGIN
    IF quote_request_key IS NULL OR quote_request_key !~ '^[A-Za-z0-9_-]{1,128}$'
        OR selected_supplier_quote IS NULL OR selected_rule IS NULL
        OR currency_code IS NULL OR currency_code !~ '^[A-Z]{3}$'
        OR quote_cost IS NULL OR quote_price IS NULL OR quote_margin IS NULL
        OR quote_cost IN ('NaN', 'Infinity', '-Infinity')
        OR quote_price IN ('NaN', 'Infinity', '-Infinity')
        OR quote_margin IN ('NaN', 'Infinity', '-Infinity')
        OR quote_cost < 0 OR quote_margin < 0 OR quote_price <> quote_cost + quote_margin THEN
        RAISE EXCEPTION 'Invalid quote calculation or request key' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO STRICT current_deal FROM deals WHERE id = target_deal FOR UPDATE;
    SELECT * INTO stored FROM customer_quotes
    WHERE deal_id = target_deal AND request_key = quote_request_key;
    IF FOUND THEN
        IF (stored.supplier_quote_id, stored.currency, stored.margin_rule_id, stored.exchange_rate_id,
            stored.cost, stored.price, stored.margin)
            IS DISTINCT FROM (selected_supplier_quote, currency_code, selected_rule, selected_rate,
                quote_cost, quote_price, quote_margin) THEN
            RAISE EXCEPTION 'Quote request key already belongs to a different calculation' USING ERRCODE = '22023';
        END IF;
        RETURN stored;
    END IF;

    IF current_deal.status NOT IN ('quotes_received', 'quoted') OR NOT EXISTS (
        SELECT 1
        FROM jsonb_array_elements(aviation.quote_margin_input(
            target_deal, selected_supplier_quote, currency_code, NULL, selected_rate
        )->'rules') item
        WHERE (item->>'id')::bigint = selected_rule
    ) THEN
        RAISE EXCEPTION 'Selected quote, rate, or rule requires review' USING ERRCODE = '22023';
    END IF;

    SELECT coalesce(max(version), 0) + 1 INTO next_version
    FROM customer_quotes WHERE deal_id = target_deal;

    INSERT INTO customer_quotes (deal_id, version, request_key, supplier_quote_id,
        cost, margin, price, currency, margin_rule_id, exchange_rate_id)
    VALUES (target_deal, next_version, quote_request_key, selected_supplier_quote,
        quote_cost, quote_margin, quote_price, currency_code, selected_rule, selected_rate)
    RETURNING * INTO stored;

    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (target_deal, 'quote', 'customer_quote_draft',
        jsonb_build_object('request_key', quote_request_key, 'supplier_quote_id', selected_supplier_quote),
        jsonb_build_object('quote_id', stored.id, 'version', stored.version, 'price', stored.price,
            'currency', stored.currency, 'rule_id', selected_rule, 'exchange_rate_id', selected_rate));
    RETURN stored;
END
$$;

REVOKE EXECUTE ON FUNCTION aviation.record_customer_quote(bigint, bigint, text, jsonb) FROM PUBLIC;
