-- Negotiation: a buyer counter-offer on a sent quote becomes a new quote version inside the
-- 15-30% markup band (decided 2 December 2026). Prices still need the operator's approval.
CREATE TABLE aviation.negotiation_rounds (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    deal_id bigint NOT NULL REFERENCES aviation.deals,
    base_quote_id bigint NOT NULL REFERENCES aviation.customer_quotes,
    buyer_offer numeric NOT NULL CHECK (buyer_offer > 0),
    floor_price numeric NOT NULL,
    proposed_price numeric,
    decision text NOT NULL CHECK (decision IN ('accept', 'counter', 'refer')),
    quote_id bigint REFERENCES aviation.customer_quotes,
    actor text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK ((decision = 'refer') = (proposed_price IS NULL))
);

CREATE FUNCTION aviation.propose_negotiation(target_deal bigint, target_quote bigint, offer numeric, actor text)
RETURNS aviation.negotiation_rounds
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    base customer_quotes%ROWTYPE;
    rec negotiation_rounds%ROWTYPE;
    places integer;
    floor_at numeric;
    proposal numeric;
    choice text;
    revised customer_quotes%ROWTYPE;
BEGIN
    IF actor IS NULL OR actor !~ '^(admin:[1-9][0-9]*|agent:negotiation)$'
       OR offer IS NULL OR offer <= 0 OR offer IN ('NaN', 'Infinity') THEN RETURN NULL; END IF;
    PERFORM 1 FROM deals WHERE id = target_deal AND status = 'quoted' FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT * INTO base FROM customer_quotes WHERE id = target_quote AND deal_id = target_deal AND status = 'sent';
    IF NOT FOUND THEN RETURN NULL; END IF;

    places := scale(base.price);
    -- Round up in the quote's own precision so the band is never undercut.
    floor_at := ceil(base.cost * 1.15 * 10::numeric ^ places) / 10::numeric ^ places;
    offer := ceil(offer * 10::numeric ^ places) / 10::numeric ^ places;
    IF floor_at > base.price THEN
        choice := 'refer';  -- the quoted price is already below the band: the operator decides
    ELSIF offer >= base.price THEN
        choice := 'accept'; proposal := base.price;
    ELSIF offer >= floor_at THEN
        choice := 'accept'; proposal := offer;
    ELSE
        choice := 'counter';
        proposal := greatest(floor_at, ceil((offer + base.price) / 2 * 10::numeric ^ places) / 10::numeric ^ places);
    END IF;

    INSERT INTO negotiation_rounds (deal_id, base_quote_id, buyer_offer, floor_price, proposed_price, decision, actor)
    VALUES (target_deal, target_quote, round(offer, places), round(floor_at, places), round(proposal, places), choice, actor)
    RETURNING * INTO rec;

    IF proposal IS NOT NULL AND proposal < base.price THEN
        INSERT INTO customer_quotes (deal_id, version, request_key, supplier_quote_id, cost, margin, price,
            currency, margin_rule_id, exchange_rate_id)
        SELECT target_deal, max(q.version) + 1, 'negotiation-' || rec.id, base.supplier_quote_id, base.cost,
            rec.proposed_price - base.cost, rec.proposed_price, base.currency, base.margin_rule_id, base.exchange_rate_id
        FROM customer_quotes q WHERE q.deal_id = target_deal
        RETURNING * INTO revised;
        UPDATE negotiation_rounds SET quote_id = revised.id WHERE id = rec.id RETURNING * INTO rec;
    END IF;

    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (target_deal, actor, 'negotiation_round',
        jsonb_build_object('base_quote_id', target_quote, 'buyer_offer', offer),
        jsonb_build_object('round_id', rec.id, 'decision', choice, 'proposed_price', rec.proposed_price,
            'floor_price', floor_at, 'quote_id', rec.quote_id, 'version', revised.version));
    RETURN rec;
END
$$;

CREATE FUNCTION aviation.panel_negotiation_rounds(target_deal bigint)
RETURNS TABLE (id bigint, base_version integer, buyer_offer text, floor_price text, proposed_price text,
    decision text, quote_version integer, actor text, created_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT n.id, b.version, n.buyer_offer::text, n.floor_price::text, n.proposed_price::text,
        n.decision, q.version, n.actor, n.created_at
    FROM negotiation_rounds n JOIN customer_quotes b ON b.id = n.base_quote_id
    LEFT JOIN customer_quotes q ON q.id = n.quote_id
    WHERE n.deal_id = target_deal ORDER BY n.id DESC LIMIT 50;
$$;

REVOKE ALL ON FUNCTION aviation.propose_negotiation(bigint, bigint, numeric, text),
    aviation.panel_negotiation_rounds(bigint) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.propose_negotiation(bigint, bigint, numeric, text),
            aviation.panel_negotiation_rounds(bigint) TO aviation_quote;
    END IF;
END
$$;
