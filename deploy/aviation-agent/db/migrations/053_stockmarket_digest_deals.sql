-- StockMarket digest lines become live deals (decided 13-14 December 2026: start automatically, the operator adds the
-- buyer's email). The digest names the buyer company but not its email, so the buyer gets a placeholder address
-- ending @email-needed.invalid (never deliverable) until the operator enters the real one. The deal starts in
-- sourcing with a supplier search queued; found suppliers get RFQs (052). No buyer quote is drafted while the
-- email is missing, and the board asks the operator for it.
CREATE FUNCTION aviation.record_stockmarket_digest(event_key text, items jsonb)
RETURNS bigint[]
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    item jsonb;
    buyer_name text;
    quantity integer;
    codes text[];
    normalized text;
    buyer bigint;
    part bigint;
    deal bigint;
    ids bigint[] := '{}';
BEGIN
    FOR item IN SELECT value FROM jsonb_array_elements(coalesce(items, '[]')) LOOP
        buyer_name := btrim(item->>'buyer_company');
        quantity := CASE WHEN item->>'quantity' ~ '^[1-9][0-9]{0,8}$' THEN (item->>'quantity')::integer END;
        codes := ARRAY(SELECT x.c FROM unnest(regexp_split_to_array(upper(coalesce(item->>'condition', '')), '[[:space:],/]+'))
                       WITH ORDINALITY AS x(c, o) WHERE x.c IN ('NE', 'NS', 'OH', 'SV', 'AR') GROUP BY x.c ORDER BY min(x.o));
        normalized := upper(regexp_replace(coalesce(item->>'part_number', ''), '[[:space:]‐‑–—-]', '', 'g'));
        -- Lines without a clear quantity, condition, part or company stay in the digest; nothing is inferred.
        CONTINUE WHEN buyer_name IS NULL OR length(buyer_name) NOT BETWEEN 2 AND 150 OR quantity IS NULL
            OR cardinality(codes) = 0 OR normalized !~ '^[A-Z0-9][A-Z0-9./_]{0,79}$';

        SELECT id INTO buyer FROM contacts WHERE type = 'buyer' AND lower(contacts.company) = lower(buyer_name)
            AND email NOT LIKE '%@email-needed.invalid' ORDER BY id LIMIT 1;
        IF buyer IS NULL THEN
            INSERT INTO contacts (company, email, type)
            VALUES (buyer_name, 'buyer-' || left(md5(lower(buyer_name)), 12) || '@email-needed.invalid', 'buyer')
            ON CONFLICT (email, type) DO NOTHING;
            SELECT id INTO STRICT buyer FROM contacts
            WHERE email = 'buyer-' || left(md5(lower(buyer_name)), 12) || '@email-needed.invalid' AND type = 'buyer';
        END IF;
        INSERT INTO parts (part_number, aliases) VALUES (normalized, ARRAY[item->>'part_number'])
        ON CONFLICT (part_number) DO UPDATE SET aliases = CASE WHEN excluded.aliases[1] = ANY (parts.aliases)
            THEN parts.aliases ELSE parts.aliases || excluded.aliases END
        RETURNING id INTO part;

        -- The same buyer and part in a later digest is the same request.
        INSERT INTO deals (buyer_id, part_id, qty, condition, alternate_conditions, source, source_request_id, status)
        VALUES (buyer, part, quantity, codes[1], codes[2:], 'stockmarket.aero', buyer_name, 'new')
        ON CONFLICT (source, source_request_id, part_id) DO NOTHING RETURNING id INTO deal;
        CONTINUE WHEN deal IS NULL;
        UPDATE deals SET status = 'sourcing' WHERE id = deal;
        INSERT INTO supplier_searches (deal_id, requested_by) VALUES (deal, 'agent:supplier_finder') ON CONFLICT DO NOTHING;
        INSERT INTO audit_log (deal_id, actor, action, input, output)
        VALUES (deal, 'agent:intake', 'stockmarket_deal_created', jsonb_build_object('gmail_id', event_key),
            jsonb_build_object('company', buyer_name, 'next', 'supplier search; the operator adds the buyer email'));
        ids := ids || deal;
    END LOOP;
    RETURN ids;
END
$$;

-- The operator enters the buyer's real email; a buyer already known by that email takes the deal.
CREATE FUNCTION aviation.set_deal_buyer_email(target_deal bigint, new_email text, actor text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    placeholder contacts%ROWTYPE;
    buyer bigint;
BEGIN
    new_email := lower(btrim(new_email));
    IF actor IS NULL OR actor !~ '^admin:[1-9][0-9]*$' OR new_email IS NULL OR length(new_email) > 254
       OR new_email !~ '^[^[:space:]@<>]+@[^[:space:]@<>]+[.][a-z]{2,}$' OR new_email LIKE '%@email-needed.invalid' THEN
        RETURN NULL;
    END IF;
    SELECT c.* INTO placeholder FROM deals d JOIN contacts c ON c.id = d.buyer_id
    WHERE d.id = target_deal AND d.status NOT IN ('delivered', 'lost', 'cancelled') FOR UPDATE OF d;
    IF NOT FOUND OR placeholder.email NOT LIKE '%@email-needed.invalid' THEN RETURN NULL; END IF;
    INSERT INTO contacts (company, email, type) VALUES (placeholder.company, new_email, 'buyer') ON CONFLICT (email, type) DO NOTHING;
    SELECT id INTO STRICT buyer FROM contacts WHERE email = new_email AND type = 'buyer';
    -- Every open deal of this placeholder buyer gets the real address.
    UPDATE deals SET buyer_id = buyer WHERE buyer_id = placeholder.id AND status NOT IN ('delivered', 'lost', 'cancelled');
    INSERT INTO audit_log (deal_id, actor, action, output)
    VALUES (target_deal, actor, 'buyer_email_added', jsonb_build_object('email', new_email));
    RETURN target_deal;
END
$$;

DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.record_intake(text,text,text,text,jsonb)', '
    IF origin = ''gmail'' THEN
        INSERT INTO email_messages', '
    IF origin = ''gmail'' AND classification->>''marketplace'' = ''stockmarket''
       AND sender ~* ''[@.]stockmarket[.]aero$'' THEN
        ids := aviation.record_stockmarket_digest(event_key, classification->''parts'');
    END IF;
    IF origin = ''gmail'' THEN
        INSERT INTO email_messages'],
        ['aviation.claim_auto_buyer_quotes(integer)', 'WHERE d.status = ''quotes_received'' AND cardinality(q.review_reasons) = 0',
         'WHERE d.status = ''quotes_received'' AND cardinality(q.review_reasons) = 0
          AND NOT EXISTS (SELECT FROM contacts k WHERE k.id = d.buyer_id AND k.email LIKE ''%@email-needed.invalid'')'],
        ['aviation.panel_agent_board()', '            WHEN a.action ~ ''needs_review''',
         '            WHEN c.email LIKE ''%@email-needed.invalid''
                THEN ''You: add the buyer''''s email from StockMarket (the agent is already sourcing)''
            WHEN a.action ~ ''needs_review''']
    ];
    i integer;
    fn regprocedure;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        fn := edits[i][1]::regprocedure;
        def := pg_get_functiondef(fn);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '053: % does not contain % exactly once', fn, edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;

REVOKE ALL ON FUNCTION aviation.record_stockmarket_digest(text, jsonb), aviation.set_deal_buyer_email(bigint, text, text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_intake') THEN
        GRANT EXECUTE ON FUNCTION aviation.record_stockmarket_digest(text, jsonb) TO aviation_intake;
    END IF;
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.set_deal_buyer_email(bigint, text, text) TO aviation_quote;
    END IF;
END
$$;
