-- What the buyer told us before we quoted: the aircraft the part is for and their target price (a budget or a
-- competing offer). The agent reads each buyer email on an unquoted deal once and keeps only values the buyer wrote.
-- Supplier follow-ups (039) then answer aircraft questions and ask for a cost that keeps the 15% minimum markup
-- under the buyer's target. All arithmetic is here, never in the AI.
ALTER TABLE aviation.deals
    ADD COLUMN aircraft text CHECK (length(aircraft) BETWEEN 1 AND 120),
    ADD COLUMN buyer_target_unit_price numeric CHECK (buyer_target_unit_price > 0),
    ADD COLUMN buyer_target_currency text CHECK (buyer_target_currency ~ '^[A-Z]{3}$'),
    ADD CONSTRAINT deals_buyer_target_pair CHECK ((buyer_target_unit_price IS NULL) = (buyer_target_currency IS NULL));

CREATE TABLE aviation.buyer_context_reviews (
    gmail_id text PRIMARY KEY REFERENCES aviation.email_messages,
    deal_id bigint NOT NULL REFERENCES aviation.deals,
    outcome text NOT NULL DEFAULT 'claimed' CHECK (outcome IN ('claimed', 'recorded', 'nothing', 'failed')),
    note text CHECK (length(note) <= 300),
    claimed_at timestamptz NOT NULL DEFAULT now(),
    reviewed_at timestamptz
);

-- Buyer mail and the original request on deals not yet quoted, each once, only in draft or send mode.
CREATE FUNCTION aviation.claim_buyer_context(batch integer)
RETURNS TABLE (gmail_id text, deal_id bigint)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    INSERT INTO buyer_context_reviews (gmail_id, deal_id)
    SELECT m.gmail_id, m.deal_id FROM email_messages m JOIN deals d ON d.id = m.deal_id
    WHERE m.category IN ('buyer_mail', 'buy_request') AND d.status IN ('new', 'sourcing', 'rfq_sent', 'quotes_received')
      AND (SELECT c.mode FROM aviation.agent_control() c) IN ('draft', 'send')
      AND NOT EXISTS (SELECT FROM buyer_context_reviews r WHERE r.gmail_id = m.gmail_id)
    ORDER BY m.gmail_id LIMIT least(greatest(batch, 1), 10)
    ON CONFLICT DO NOTHING
    RETURNING buyer_context_reviews.gmail_id, buyer_context_reviews.deal_id;
$$;

-- facts: {aircraft, target_price, currency, price_basis: each|total|null}, each already checked against the buyer's text.
-- A later email replaces earlier facts; a total is divided by the deal quantity; no basis counts only for quantity 1.
CREATE FUNCTION aviation.record_buyer_context(target_gmail text, facts jsonb, failure text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    review buyer_context_reviews%ROWTYPE;
    wanted deals%ROWTYPE;
    plane text := left(nullif(btrim(regexp_replace(facts->>'aircraft', '\s+', ' ', 'g')), ''), 120);
    price text := facts->>'target_price';
    money text := upper(facts->>'currency');
    basis text := facts->>'price_basis';
    unit numeric;
    result text;
    remark text := failure;
BEGIN
    SELECT * INTO review FROM buyer_context_reviews WHERE gmail_id = target_gmail AND outcome = 'claimed' FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT * INTO wanted FROM deals WHERE id = review.deal_id FOR UPDATE;

    IF failure IS NOT NULL OR facts IS NULL THEN
        result := 'failed'; remark := coalesce(failure, 'no facts');
    ELSE
        IF price ~ '^\d{1,14}(\.\d{1,4})?$' AND money ~ '^[A-Z]{3}$' AND price::numeric > 0 THEN
            unit := CASE WHEN basis = 'each' OR (basis IS NULL AND wanted.qty = 1) THEN price::numeric
                         WHEN basis = 'total' THEN round(price::numeric / wanted.qty, 4) END;
            IF unit IS NULL THEN remark := 'target price without each or total ignored'; END IF;
        END IF;
        UPDATE deals SET aircraft = coalesce(plane, aircraft),
            buyer_target_unit_price = coalesce(unit, buyer_target_unit_price),
            buyer_target_currency = CASE WHEN unit IS NULL THEN buyer_target_currency ELSE money END
        WHERE id = wanted.id;
        result := CASE WHEN plane IS NOT NULL OR unit IS NOT NULL THEN 'recorded' ELSE 'nothing' END;
    END IF;

    UPDATE buyer_context_reviews SET outcome = result, note = left(remark, 300), reviewed_at = now()
    WHERE gmail_id = target_gmail;
    IF result <> 'nothing' THEN
        INSERT INTO audit_log (deal_id, actor, action, input, output)
        VALUES (wanted.id, 'agent:buyer-context', CASE WHEN result = 'recorded' THEN 'buyer_context_recorded' ELSE 'buyer_context_failed' END,
            jsonb_build_object('gmail_id', target_gmail),
            jsonb_build_object('aircraft', plane, 'target_unit_price', unit, 'currency', CASE WHEN unit IS NOT NULL THEN money END,
                'note', left(remark, 300)));
    END IF;
    RETURN result;
END
$$;

-- Same as 039, plus: an aircraft question is answered from the deal, and a buyer target sets the price we ask for.
CREATE OR REPLACE FUNCTION aviation.supplier_follow_up_body(target_gmail text)
RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH offer AS (
        SELECT q.*, r.id AS rfq_number, d.id AS deal, d.qty, d.condition AS wanted, d.alternate_conditions,
               d.certs_required, coalesce(p.aliases[1], p.part_number) AS part_number, d.aircraft,
               NOT (q.review_reasons && ARRAY['price_basis', 'currency']) AS comparable,
               -- The most we can pay and still sell at the buyer's target with the 15% minimum markup on cost.
               CASE WHEN d.buyer_target_currency = q.currency
                    THEN floor(d.buyer_target_unit_price / 1.15 * 100) / 100 END AS target_cost
        FROM supplier_reply_reviews v JOIN supplier_quotes q ON q.id = v.quote_id
        JOIN rfqs r ON r.id = q.rfq_id JOIN deals d ON d.id = r.deal_id JOIN parts p ON p.id = d.part_id
        WHERE v.gmail_id = target_gmail
    ), rival AS (
        SELECT min(x.price) AS price FROM offer o
        JOIN rfqs xr ON xr.deal_id = o.deal JOIN supplier_quotes x ON x.rfq_id = xr.id
        WHERE o.comparable AND x.id <> o.id AND x.currency = o.currency AND x.price > 0 AND x.price < o.price
          AND NOT (x.review_reasons && ARRAY['price_basis', 'currency'])
          AND (x.valid_until IS NULL OR x.valid_until > now())
    ), wanted AS (
        SELECT o.wanted || CASE WHEN cardinality(o.alternate_conditions) > 0
                   THEN ' (also acceptable: ' || array_to_string(o.alternate_conditions, ', ') || ')' ELSE '' END AS condition,
               coalesce(nullif(array_to_string(o.certs_required, ', '), ''), 'certificates and traceability') AS certs
        FROM offer o
    ), asks AS (
        SELECT row_number() OVER (ORDER BY a.position) || '. ' || a.line AS line
        FROM offer o CROSS JOIN wanted w CROSS JOIN LATERAL (VALUES
            (1, CASE WHEN 'price_basis' = ANY (o.review_reasons)
                THEN 'Is ' || coalesce(o.currency || ' ', '') || o.price || ' the price per unit or for the full quantity of ' || o.qty || '?' END),
            (2, CASE WHEN 'currency' = ANY (o.review_reasons) THEN 'The currency of your price.' END),
            (3, CASE WHEN 'condition' = ANY (o.review_reasons) THEN 'The condition of the parts (we require ' || w.condition || ').' END),
            (4, CASE WHEN 'condition_not_accepted' = ANY (o.review_reasons)
                THEN 'We require ' || w.condition || '. Can you offer that condition?' END),
            (5, CASE WHEN o.review_reasons && ARRAY['certificates', 'certificates_missing']
                THEN 'That each unit comes with ' || w.certs || '.' END),
            (6, CASE WHEN 'quantity' = ANY (o.review_reasons) THEN 'Whether you can supply the full quantity of ' || o.qty || '.' END),
            (7, CASE WHEN o.valid_until IS NULL THEN 'How long your quote is valid.' END)
        ) a (position, line)
        WHERE a.line IS NOT NULL
    )
    SELECT concat_ws(E'\n',
        'Hello,', '',
        'Thank you for your quote for part number ' || o.part_number || ' (RFQ ' || o.rfq_number || ').',
        CASE WHEN o.aircraft IS NOT NULL
              AND o.supplier_note ~* '(aircraft|a/c|tail|registration|msn|serial|application|fitted|install)'
             THEN E'\nThe parts are for a ' || o.aircraft || '.' END,
        CASE WHEN EXISTS (SELECT FROM asks) THEN E'\nTo complete our review, please confirm:\n'
            || (SELECT string_agg(line, E'\n' ORDER BY line) FROM asks) END,
        '',
        CASE WHEN o.target_cost IS NOT NULL AND (NOT o.comparable OR o.price > o.target_cost)
             THEN 'To proceed, we need a price of ' || o.currency || ' ' || to_char(o.target_cost, 'FM999999999990.00')
                  || ' per unit or lower. Can you meet it?'
             WHEN rival.price IS NOT NULL
             THEN 'We have received a lower offer of ' || o.currency || ' ' || rival.price
                  || ' per unit for the same part. Can you match or improve on it?'
             ELSE 'Please let us know your best price for the quantity of ' || o.qty || '.' END,
        E'\n' || (SELECT signature FROM agent_controls WHERE id = 1))
    FROM offer o CROSS JOIN rival;
$$;

REVOKE ALL ON FUNCTION aviation.claim_buyer_context(integer), aviation.record_buyer_context(text, jsonb, text) FROM PUBLIC;
DO $$
DECLARE role_name text;
BEGIN
    FOREACH role_name IN ARRAY ARRAY['aviation_sourcing', 'aviation_intake'] LOOP
        IF EXISTS (SELECT FROM pg_roles WHERE rolname = role_name) THEN
            EXECUTE format('GRANT EXECUTE ON FUNCTION aviation.claim_buyer_context(integer), '
                || 'aviation.record_buyer_context(text, jsonb, text) TO %I', role_name);
        END IF;
    END LOOP;
END
$$;
