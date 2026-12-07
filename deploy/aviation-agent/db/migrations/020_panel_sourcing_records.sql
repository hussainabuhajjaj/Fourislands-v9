CREATE FUNCTION aviation.edit_panel_buyer(target_deal bigint, company_name text, contact_email text, reviewer text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE buyer bigint;
DECLARE previous_buyer bigint;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$'
        OR coalesce(btrim(company_name),'')='' OR length(company_name)>160
        OR contact_email IS NULL OR length(contact_email)>254
        OR contact_email !~ '^[^[:space:]@<>]+@[^[:space:]@<>]+[.][^[:space:]@<>]+$' THEN RETURN NULL; END IF;
    SELECT buyer_id INTO previous_buyer FROM deals WHERE id=target_deal
        AND source='stockmarket.aero' AND status IN ('new','needs_review') FOR UPDATE;
    IF NOT FOUND OR EXISTS (SELECT FROM rfqs WHERE deal_id=target_deal) THEN RETURN NULL; END IF;
    IF EXISTS (SELECT FROM deal_supplier_listings l JOIN contacts c ON c.id=l.supplier_id
        WHERE l.deal_id=target_deal AND c.email=lower(contact_email)) THEN RETURN NULL; END IF;
    INSERT INTO contacts(company,email,type) VALUES (btrim(company_name),lower(contact_email),'buyer')
        ON CONFLICT(email,type) DO NOTHING;
    SELECT id INTO STRICT buyer FROM contacts WHERE email=lower(contact_email) AND type='buyer' FOR UPDATE;
    IF NOT EXISTS (SELECT FROM deals WHERE buyer_id=buyer AND id<>target_deal) THEN
        UPDATE contacts SET company=btrim(company_name) WHERE id=buyer;
    ELSIF NOT EXISTS (SELECT FROM contacts WHERE id=buyer AND company=btrim(company_name)) THEN
        RETURN NULL;
    END IF;
    UPDATE deals SET buyer_id=buyer WHERE id=target_deal;
    INSERT INTO audit_log(deal_id,actor,action,input,output)
    VALUES(target_deal,reviewer,'marketplace_buyer_edited',jsonb_build_object('buyer_id',previous_buyer),jsonb_build_object('buyer_id',buyer));
    RETURN target_deal;
END
$$;

CREATE FUNCTION aviation.edit_panel_supplier_listing(target_deal bigint, target_listing bigint,
    company_name text, contact_email text, listed_part text, listed_condition text, listed_quantity integer, reviewer text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE old_listing deal_supplier_listings%ROWTYPE;
DECLARE saved bigint;
DECLARE supplier bigint;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$' THEN RETURN NULL; END IF;
    PERFORM 1 FROM deals WHERE id=target_deal AND status IN ('new','needs_review','sourcing') FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT * INTO old_listing FROM deal_supplier_listings WHERE id=target_listing AND deal_id=target_deal FOR UPDATE;
    IF NOT FOUND OR EXISTS (SELECT FROM rfqs WHERE deal_id=target_deal AND supplier_id=old_listing.supplier_id)
        OR EXISTS (SELECT FROM rfqs r JOIN contacts c ON c.id=r.supplier_id
            WHERE r.deal_id=target_deal AND c.email=lower(contact_email)) THEN RETURN NULL; END IF;
    saved:=aviation.record_deal_supplier_listing(target_deal,company_name,contact_email,listed_part,listed_condition,listed_quantity);
    IF saved IS NULL THEN RETURN NULL; END IF;
    IF saved<>target_listing THEN DELETE FROM deal_supplier_listings WHERE id=target_listing; END IF;
    SELECT supplier_id INTO STRICT supplier FROM deal_supplier_listings WHERE id=saved;
    PERFORM 1 FROM contacts WHERE id=supplier FOR UPDATE;
    IF NOT EXISTS (SELECT FROM deal_supplier_listings WHERE supplier_id=supplier AND deal_id<>target_deal)
        AND NOT EXISTS (SELECT FROM rfqs WHERE supplier_id=supplier) THEN
        UPDATE contacts SET company=btrim(company_name) WHERE id=supplier;
    END IF;
    INSERT INTO audit_log(deal_id,actor,action,input,output)
    VALUES(target_deal,reviewer,'supplier_listing_edited',jsonb_build_object('listing_id',target_listing),jsonb_build_object('listing_id',saved));
    RETURN saved;
END
$$;

CREATE FUNCTION aviation.remove_panel_sourcing_record(target_deal bigint, target_record bigint, record_type text, reviewer text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE removed bigint;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$' THEN RETURN NULL; END IF;
    PERFORM 1 FROM deals WHERE id=target_deal AND status IN ('new','needs_review','sourcing') FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    IF record_type='listing' THEN
        DELETE FROM deal_supplier_listings l WHERE l.deal_id=target_deal AND l.id=target_record
            AND NOT EXISTS (SELECT FROM rfqs WHERE deal_id=target_deal AND supplier_id=l.supplier_id)
        RETURNING id INTO removed;
    ELSIF record_type='rfq' THEN
        DELETE FROM rfqs r WHERE r.deal_id=target_deal AND r.id=target_record AND r.status='draft'
            AND r.sent_at IS NULL AND r.gmail_draft_id IS NULL AND r.draft_claimed_at IS NULL
            AND r.invoice_ninja_rfq_id IS NULL AND r.invoice_ninja_export_claimed_at IS NULL
            AND NOT EXISTS (SELECT FROM supplier_quotes WHERE rfq_id=r.id)
        RETURNING id INTO removed;
    END IF;
    IF removed IS NOT NULL THEN
        INSERT INTO audit_log(deal_id,actor,action,input)
        VALUES(target_deal,reviewer,'sourcing_record_removed',jsonb_build_object('type',record_type,'id',removed));
    END IF;
    RETURN removed;
END
$$;

REVOKE EXECUTE ON FUNCTION aviation.edit_panel_buyer(bigint,text,text,text),
    aviation.edit_panel_supplier_listing(bigint,bigint,text,text,text,text,integer,text),
    aviation.remove_panel_sourcing_record(bigint,bigint,text,text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname='aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.edit_panel_buyer(bigint,text,text,text),
            aviation.edit_panel_supplier_listing(bigint,bigint,text,text,text,text,integer,text),
            aviation.remove_panel_sourcing_record(bigint,bigint,text,text) TO aviation_quote;
    END IF;
END
$$;

CREATE OR REPLACE FUNCTION aviation.record_deal_supplier_listing(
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
    WHERE NOT EXISTS (SELECT FROM rfqs WHERE deal_id=target_deal AND supplier_id=supplier)
    RETURNING id INTO listing;
    RETURN listing;
END
$$;


CREATE FUNCTION aviation.panel_rfq_status(target_deal bigint, target_rfq bigint DEFAULT NULL)
RETURNS TABLE (rfq_id bigint, vendor_id text, external_id text, status text, sent_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT r.id,r.invoice_ninja_vendor_id,r.invoice_ninja_rfq_id,r.status,r.sent_at
    FROM rfqs r WHERE r.deal_id=target_deal AND (target_rfq IS NULL OR r.id=target_rfq);
$$;

CREATE FUNCTION aviation.sync_panel_sent_rfq(target_deal bigint, target_rfq bigint, verified_external_id text, reviewer text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE current_state deal_status;
DECLARE linked rfqs%ROWTYPE;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$' OR verified_external_id IS NULL THEN RETURN NULL; END IF;
    SELECT d.status INTO current_state FROM deals d WHERE d.id=target_deal FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT * INTO linked FROM rfqs WHERE id=target_rfq AND deal_id=target_deal
        AND invoice_ninja_rfq_id=verified_external_id FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    IF linked.sent_at IS NOT NULL THEN RETURN linked.id; END IF;
    IF current_state NOT IN ('sourcing','rfq_sent','quotes_received') OR linked.status<>'draft' THEN RETURN NULL; END IF;
    UPDATE rfqs SET status='sent',sent_at=now() WHERE id=target_rfq;
    UPDATE deals SET status='rfq_sent' WHERE id=target_deal AND status='sourcing';
    INSERT INTO audit_log(deal_id,actor,action,input)
    VALUES(target_deal,reviewer,'supplier_rfq_send_verified',jsonb_build_object('rfq_id',target_rfq,'invoice_ninja_rfq_id',verified_external_id));
    RETURN target_rfq;
END
$$;

CREATE FUNCTION aviation.panel_supplier_offers(target_deal bigint)
RETURNS TABLE (id bigint, rfq_id bigint, supplier text, price text, currency text, condition text,
    lead_time_days integer, certificates text, moq integer, valid_until timestamptz, review_reasons text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT q.id,r.id,c.company,q.price::text,q.currency,q.condition,q.lead_time_days,
        array_to_string(q.certs_offered,', '),q.moq,q.valid_until,array_to_string(q.review_reasons,', ')
    FROM supplier_quotes q JOIN rfqs r ON r.id=q.rfq_id JOIN contacts c ON c.id=r.supplier_id
    WHERE r.deal_id=target_deal ORDER BY q.id DESC;
$$;

REVOKE EXECUTE ON FUNCTION aviation.panel_rfq_status(bigint,bigint),
    aviation.sync_panel_sent_rfq(bigint,bigint,text,text), aviation.panel_supplier_offers(bigint) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname='aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_rfq_status(bigint,bigint),
            aviation.sync_panel_sent_rfq(bigint,bigint,text,text), aviation.panel_supplier_offers(bigint) TO aviation_quote;
    END IF;
END
$$;
