CREATE TABLE aviation.deal_supplier_listings (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    deal_id bigint NOT NULL REFERENCES aviation.deals,
    supplier_id bigint NOT NULL REFERENCES aviation.contacts,
    part_number text NOT NULL CHECK (length(btrim(part_number)) BETWEEN 1 AND 100),
    condition text NOT NULL CHECK (condition IN ('NE','NS','OH','SV','AR')),
    quantity integer NOT NULL CHECK (quantity > 0),
    UNIQUE (deal_id, supplier_id, part_number, condition)
);

CREATE FUNCTION aviation.record_deal_supplier_listing(
    target_deal bigint, company_name text, contact_email text, listed_part text,
    listed_condition text, listed_quantity integer
) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    buyer_email text;
    supplier bigint;
    listing bigint;
BEGIN
    SELECT c.email INTO buyer_email FROM deals d JOIN contacts c ON c.id = d.buyer_id
    WHERE d.id = target_deal AND d.status IN ('new','needs_review','sourcing') FOR UPDATE OF d;
    IF NOT FOUND OR contact_email IS NULL OR lower(contact_email) = buyer_email
        OR contact_email !~ '^[^[:space:]@<>]+@[^[:space:]@<>]+[.][^[:space:]@<>]+$'
        OR length(contact_email) > 254 OR company_name IS NULL
        OR length(btrim(company_name)) NOT BETWEEN 1 AND 160
        OR listed_part IS NULL OR length(btrim(listed_part)) NOT BETWEEN 1 AND 100
        OR upper(regexp_replace(listed_part, '[[:space:]‐‑–—-]', '', 'g')) !~ '^[A-Z0-9][A-Z0-9./_]{0,79}$'
        OR listed_condition IS NULL OR listed_condition NOT IN ('NE','NS','OH','SV','AR')
        OR listed_quantity IS NULL OR listed_quantity < 1 THEN
        RETURN NULL;
    END IF;

    INSERT INTO contacts (company,email,type) VALUES (btrim(company_name),lower(contact_email),'supplier')
    ON CONFLICT (email,type) DO NOTHING;
    SELECT id INTO STRICT supplier FROM contacts WHERE email=lower(contact_email) AND type='supplier';
    INSERT INTO deal_supplier_listings (deal_id,supplier_id,part_number,condition,quantity)
    VALUES (target_deal,supplier,upper(regexp_replace(listed_part, '[[:space:]‐‑–—-]', '', 'g')),listed_condition,listed_quantity)
    ON CONFLICT (deal_id,supplier_id,part_number,condition) DO UPDATE SET quantity=excluded.quantity
    RETURNING id INTO listing;
    RETURN listing;
END
$$;

CREATE FUNCTION aviation.panel_supplier_listings(target_deal bigint)
RETURNS TABLE (id bigint, company text, email text, part_number text, condition text, quantity integer,
    part_matches boolean, condition_matches boolean, quantity_covers boolean, rfq_id bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT l.id,c.company,c.email,l.part_number,l.condition,l.quantity,
        l.part_number=p.part_number, coalesce(l.condition=upper(d.condition),false), l.quantity>=d.qty, r.id
    FROM deal_supplier_listings l JOIN contacts c ON c.id=l.supplier_id
    JOIN deals d ON d.id=l.deal_id JOIN parts p ON p.id=d.part_id
    LEFT JOIN rfqs r ON r.deal_id=l.deal_id AND r.supplier_id=l.supplier_id
        AND l.part_number=p.part_number AND l.condition=upper(d.condition)
    WHERE l.deal_id=target_deal ORDER BY l.id;
$$;

CREATE FUNCTION aviation.approve_deal_supplier_listing(target_deal bigint, target_listing bigint, reviewer text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    candidate deal_supplier_listings%ROWTYPE;
    state deal_status;
    rfq bigint;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$' THEN RETURN NULL; END IF;
    SELECT status INTO state FROM deals WHERE id=target_deal FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT * INTO candidate FROM deal_supplier_listings WHERE id=target_listing AND deal_id=target_deal FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    IF NOT EXISTS (SELECT FROM aviation.panel_supplier_listings(target_deal) l
        WHERE l.id=target_listing AND l.part_matches AND l.condition_matches AND l.quantity_covers) THEN
        RETURN NULL;
    END IF;
    SELECT id INTO rfq FROM rfqs WHERE deal_id=target_deal AND supplier_id=candidate.supplier_id;
    IF rfq IS NOT NULL THEN RETURN rfq; END IF;
    IF state NOT IN ('new','needs_review','sourcing') THEN RETURN NULL; END IF;
    UPDATE deals SET status='sourcing' WHERE id=target_deal AND status<>'sourcing';
    INSERT INTO rfqs (deal_id,supplier_id) VALUES (target_deal,candidate.supplier_id)
    ON CONFLICT (deal_id,supplier_id) DO NOTHING RETURNING id INTO rfq;
    IF FOUND THEN
        INSERT INTO audit_log (deal_id,actor,action,input,output)
        VALUES (target_deal,reviewer,'supplier_listing_approved',
            jsonb_build_object('listing_id',target_listing,'quantity',candidate.quantity,'condition',candidate.condition),
            jsonb_build_object('rfq_id',rfq));
        RETURN rfq;
    END IF;
    SELECT id INTO rfq FROM rfqs WHERE deal_id=target_deal AND supplier_id=candidate.supplier_id;
    RETURN rfq;
END
$$;

REVOKE EXECUTE ON FUNCTION aviation.record_deal_supplier_listing(bigint,text,text,text,text,integer),
    aviation.panel_supplier_listings(bigint), aviation.approve_deal_supplier_listing(bigint,bigint,text) FROM PUBLIC;

DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname='aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.record_deal_supplier_listing(bigint,text,text,text,text,integer),
            aviation.panel_supplier_listings(bigint), aviation.approve_deal_supplier_listing(bigint,bigint,text) TO aviation_quote;
    END IF;
END
$$;
