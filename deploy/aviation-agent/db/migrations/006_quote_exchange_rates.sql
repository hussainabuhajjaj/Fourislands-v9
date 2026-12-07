CREATE TABLE aviation.exchange_rates (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    base text NOT NULL CHECK (base ~ '^[A-Z]{3}$'),
    quote text NOT NULL CHECK (quote ~ '^[A-Z]{3}$' AND quote <> base),
    rate numeric(18, 8) NOT NULL CHECK (rate > 0 AND rate <> 'NaN'::numeric),
    observed_at timestamptz NOT NULL,
    source text NOT NULL CHECK (btrim(source) <> ''),
    UNIQUE (base, quote, observed_at, source)
);

ALTER TABLE aviation.customer_quotes
    ADD COLUMN exchange_rate_id bigint REFERENCES aviation.exchange_rates,
    ADD COLUMN margin_rule_id bigint REFERENCES aviation.margin_rules;
