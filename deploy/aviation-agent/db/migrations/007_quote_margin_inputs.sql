ALTER TABLE aviation.margin_rules
    ADD COLUMN approved boolean NOT NULL DEFAULT false;

CREATE FUNCTION aviation.quote_margin_input(
    target_deal bigint, selected_quote bigint, target_currency text,
    currency_places integer, selected_rate bigint DEFAULT NULL
) RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT jsonb_build_object(
        'unit_cost', sq.price::text, 'quantity', d.qty, 'cost_currency', sq.currency,
        'quote_currency', target_currency, 'currency_places', currency_places,
        'buyer_id', d.buyer_id, 'condition', d.condition, 'aog', d.aog,
        'rules', coalesce((
            SELECT jsonb_agg(jsonb_build_object(
                'id', m.id, 'currency', m.currency, 'margin_rate', m.margin_rate::text,
                'min_cost', m.min_cost::text, 'max_cost', m.max_cost::text,
                'min_margin', m.min_margin::text, 'handling_fee', m.handling_fee::text,
                'freight_fee', m.freight_fee::text, 'buyer_id', m.buyer_id,
                'condition', m.condition, 'aog', m.aog
            ) ORDER BY m.id)
            FROM margin_rules m
            WHERE m.approved AND m.currency = target_currency
              AND (m.buyer_id IS NULL OR m.buyer_id = d.buyer_id)
              AND (m.condition IS NULL OR upper(m.condition) = upper(d.condition))
              AND (m.aog IS NULL OR m.aog = d.aog)
        ), '[]'::jsonb),
        'exchange_rate', CASE WHEN x.id IS NOT NULL THEN jsonb_build_object(
            'id', x.id, 'base', x.base, 'quote', x.quote, 'rate', x.rate::text
        ) END
    )
    FROM deals d
    JOIN rfqs r ON r.deal_id = d.id
    JOIN supplier_quotes sq ON sq.rfq_id = r.id AND sq.id = selected_quote
    LEFT JOIN exchange_rates x ON x.id = selected_rate
      AND x.base = sq.currency AND x.quote = target_currency AND x.observed_at <= now()
    WHERE d.id = target_deal AND d.status IN ('quotes_received', 'quoted')
      AND sq.confidence >= 0.75 AND sq.price IS NOT NULL AND sq.currency IS NOT NULL
      AND sq.valid_until > now() AND sq.moq IS NOT NULL AND sq.moq <= d.qty
      AND d.condition IS NOT NULL AND upper(sq.condition) = upper(d.condition)
      AND d.certs_required <@ sq.certs_offered
      AND ((sq.currency = target_currency AND selected_rate IS NULL) OR x.id IS NOT NULL);
$$;

REVOKE EXECUTE ON FUNCTION aviation.quote_margin_input(bigint, bigint, text, integer, bigint) FROM PUBLIC;
