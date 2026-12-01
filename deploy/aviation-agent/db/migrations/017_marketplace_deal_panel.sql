CREATE FUNCTION aviation.create_marketplace_deal(
    reference text, buyer_company text, buyer_email text, display_part text,
    quantity integer, requested_condition text, certificates text, operator_id text
) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    canonical text := upper(regexp_replace(display_part, '[[:space:]‐‑–—-]', '', 'g'));
    buyer bigint;
    part bigint;
    saved deals%ROWTYPE;
    required_certs text[] := coalesce(regexp_split_to_array(nullif(btrim(certificates), ''), '[[:space:]]*,[[:space:]]*'), '{}');
BEGIN
    IF reference IS NULL OR length(btrim(reference)) NOT BETWEEN 1 AND 160
        OR buyer_company IS NULL OR length(btrim(buyer_company)) NOT BETWEEN 1 AND 160
        OR buyer_email IS NULL OR buyer_email !~ '^[^[:space:]@<>]+@[^[:space:]@<>]+[.][^[:space:]@<>]+$'
        OR length(buyer_email) > 254 OR canonical IS NULL OR canonical !~ '^[A-Z0-9][A-Z0-9./_]{0,79}$'
        OR length(display_part) > 100 OR quantity IS NULL OR quantity < 1
        OR requested_condition IS NULL OR requested_condition NOT IN ('NE','NS','OH','SV','AR')
        OR coalesce(length(certificates), 0) > 300 OR operator_id IS NULL OR operator_id !~ '^admin:[1-9][0-9]*$' THEN
        RAISE EXCEPTION 'Invalid reviewed marketplace request' USING ERRCODE = '22023';
    END IF;

    INSERT INTO contacts (company, email, type) VALUES (btrim(buyer_company), lower(buyer_email), 'buyer')
    ON CONFLICT (email, type) DO NOTHING;
    SELECT id INTO STRICT buyer FROM contacts WHERE email = lower(buyer_email) AND type = 'buyer';
    INSERT INTO parts (part_number, aliases) VALUES (canonical, ARRAY[display_part])
    ON CONFLICT (part_number) DO UPDATE SET aliases = parts.aliases || excluded.aliases
    WHERE NOT excluded.aliases[1] = ANY(parts.aliases);
    SELECT id INTO STRICT part FROM parts WHERE part_number = canonical;

    INSERT INTO deals (buyer_id, part_id, qty, condition, certs_required, source, source_request_id, status)
    VALUES (buyer, part, quantity, requested_condition, required_certs, 'stockmarket.aero', btrim(reference), 'needs_review')
    ON CONFLICT (source, source_request_id, part_id) DO NOTHING
    RETURNING * INTO saved;
    IF FOUND THEN
        INSERT INTO audit_log (deal_id, actor, action, input)
        VALUES (saved.id, operator_id, 'marketplace_deal_created', jsonb_build_object('reference', reference));
        RETURN saved.id;
    END IF;

    SELECT * INTO STRICT saved FROM deals
    WHERE source = 'stockmarket.aero' AND source_request_id = btrim(reference) AND part_id = part;
    IF (saved.buyer_id, saved.qty, saved.condition, saved.certs_required)
        IS DISTINCT FROM (buyer, quantity, requested_condition, required_certs) THEN
        RAISE EXCEPTION 'Marketplace reference already belongs to different deal details' USING ERRCODE = '22023';
    END IF;
    RETURN saved.id;
END
$$;

CREATE FUNCTION aviation.panel_deals(target_deal bigint)
RETURNS TABLE (id bigint, buyer_company text, buyer_email text, part_number text, quantity integer,
    condition text, certificates text, source text, reference text, status text)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT d.id, c.company, c.email, coalesce(p.aliases[1], p.part_number), d.qty, d.condition,
        array_to_string(d.certs_required, ', '), d.source, d.source_request_id, d.status::text
    FROM deals d JOIN contacts c ON c.id = d.buyer_id JOIN parts p ON p.id = d.part_id
    WHERE target_deal IS NULL OR d.id = target_deal
    ORDER BY d.id DESC LIMIT 100;
$$;

REVOKE EXECUTE ON FUNCTION aviation.create_marketplace_deal(text,text,text,text,integer,text,text,text),
    aviation.panel_deals(bigint) FROM PUBLIC;

DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.create_marketplace_deal(text,text,text,text,integer,text,text,text),
            aviation.panel_deals(bigint) TO aviation_quote;
    END IF;
END
$$;
