CREATE FUNCTION aviation.panel_quote_document(target_deal bigint, target_quote bigint)
RETURNS TABLE (buyer_email text, currency text, invoice_ninja_quote_id text, client_id text, currency_id text, price text, version integer)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT c.email,q.currency,q.invoice_ninja_quote_id,m.client_id,m.currency_id,q.price::text,q.version
    FROM customer_quotes q JOIN deals d ON d.id=q.deal_id JOIN contacts c ON c.id=d.buyer_id
    LEFT JOIN invoice_ninja_clients m ON m.buyer_id=c.id AND m.currency=q.currency
    WHERE q.id=target_quote AND q.deal_id=target_deal AND q.status='draft'
        AND q.export_approved_at IS NOT NULL AND d.status IN ('quotes_received','quoted');
$$;

CREATE FUNCTION aviation.map_panel_quote_client(target_deal bigint, target_quote bigint, verified_client text, verified_currency text)
RETURNS bigint
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    INSERT INTO invoice_ninja_clients AS m (buyer_id,currency,client_id,currency_id,approved_at)
    SELECT d.buyer_id,q.currency,verified_client,verified_currency,now()
    FROM aviation.panel_quote_document(target_deal,target_quote) p
    JOIN customer_quotes q ON q.id=target_quote JOIN deals d ON d.id=q.deal_id
    WHERE (verified_client IS NULL OR verified_client ~ '^[A-Za-z0-9_-]{1,128}$') AND verified_currency ~ '^[1-9][0-9]*$'
    ON CONFLICT (buyer_id,currency) DO UPDATE SET client_id=coalesce(m.client_id,excluded.client_id)
    WHERE m.currency_id=excluded.currency_id
        AND (excluded.client_id IS NULL OR m.client_id=excluded.client_id OR (m.client_id IS NULL AND m.creation_claimed_at IS NULL))
    RETURNING m.buyer_id;
$$;

CREATE FUNCTION aviation.mark_panel_quote_sent(target_deal bigint, target_quote bigint, external_id text, reviewer text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE current_state deal_status;
DECLARE candidate customer_quotes%ROWTYPE;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$' OR external_id IS NULL THEN RETURN NULL; END IF;
    SELECT status INTO current_state FROM deals WHERE id=target_deal FOR UPDATE;
    IF NOT FOUND OR current_state NOT IN ('quotes_received','quoted') THEN RETURN NULL; END IF;
    SELECT * INTO candidate FROM customer_quotes
    WHERE id=target_quote AND deal_id=target_deal AND invoice_ninja_quote_id=external_id FOR UPDATE;
    IF NOT FOUND OR candidate.export_approved_at IS NULL THEN RETURN NULL; END IF;
    IF candidate.status='sent' THEN RETURN target_quote; END IF;
    IF candidate.status<>'draft' THEN RETURN NULL; END IF;
    UPDATE customer_quotes SET status='sent' WHERE id=target_quote;
    UPDATE deals SET status='quoted' WHERE id=target_deal AND status='quotes_received';
    INSERT INTO audit_log(deal_id,actor,action,input)
    VALUES(target_deal,reviewer,'buyer_quote_send_verified',jsonb_build_object('quote_id',target_quote,'external_id',external_id));
    RETURN target_quote;
END
$$;

CREATE FUNCTION aviation.record_panel_buyer_po(target_deal bigint, target_quote bigint, po_reference text, message_id text, reviewer text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE saved buyer_purchase_orders%ROWTYPE;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$'
       OR po_reference IS NULL OR length(btrim(po_reference)) NOT BETWEEN 1 AND 160
       OR message_id IS NULL OR message_id !~ '^[A-Za-z0-9_-]{1,128}$' THEN RETURN NULL; END IF;
    PERFORM 1 FROM deals WHERE id=target_deal AND status IN ('quoted','po_received') FOR UPDATE;
    IF NOT FOUND OR NOT EXISTS (SELECT FROM customer_quotes WHERE id=target_quote AND deal_id=target_deal
        AND status='sent' AND invoice_ninja_quote_id IS NOT NULL) THEN RETURN NULL; END IF;
    SELECT * INTO saved FROM buyer_purchase_orders WHERE deal_id=target_deal;
    IF FOUND THEN
        IF (saved.customer_quote_id,saved.gmail_id,saved.po_number)=(target_quote,message_id,btrim(po_reference)) THEN
            RETURN saved.id;
        END IF;
        RETURN NULL;
    END IF;
    INSERT INTO buyer_purchase_orders(deal_id,customer_quote_id,gmail_id,po_number,verified_by)
    VALUES(target_deal,target_quote,message_id,btrim(po_reference),reviewer)
    ON CONFLICT DO NOTHING RETURNING * INTO saved;
    IF NOT FOUND THEN RETURN NULL; END IF;
    INSERT INTO audit_log(deal_id,actor,action,input)
    VALUES(target_deal,reviewer,'buyer_po_verified',jsonb_build_object('quote_id',target_quote,'buyer_po_id',saved.id));
    RETURN saved.id;
END
$$;

CREATE FUNCTION aviation.panel_deal_orders(target_deal bigint)
RETURNS TABLE (buyer_po_id bigint, po_number text, quote_version integer, invoice_id text,
    supplier_purchase_id bigint, supplier_name text, supplier_email text, quantity integer,
    unit_cost text, currency text, approved_at timestamptz, vendor_id text, purchase_order_id text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT b.id,b.po_number,q.version,b.invoice_ninja_invoice_id,s.id,c.company,c.email,s.quantity,
        s.unit_cost::text,s.currency,s.approved_at,s.invoice_ninja_vendor_id,s.invoice_ninja_purchase_order_id
    FROM buyer_purchase_orders b JOIN customer_quotes q ON q.id=b.customer_quote_id
    LEFT JOIN supplier_purchases s ON s.buyer_purchase_order_id=b.id LEFT JOIN contacts c ON c.id=s.supplier_id
    WHERE b.deal_id=target_deal;
$$;

CREATE FUNCTION aviation.approve_panel_supplier_purchase(target_deal bigint, target_purchase bigint,
    verified_vendor text, verified_currency text, reviewer text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE saved supplier_purchases%ROWTYPE;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$'
        OR verified_vendor IS NULL OR verified_vendor !~ '^[A-Za-z0-9_-]{1,128}$'
        OR verified_currency IS NULL OR verified_currency !~ '^[1-9][0-9]*$' THEN RETURN NULL; END IF;
    PERFORM 1 FROM deals WHERE id=target_deal AND status='po_received' FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT s.* INTO saved FROM supplier_purchases s JOIN buyer_purchase_orders b ON b.id=s.buyer_purchase_order_id
    WHERE b.deal_id=target_deal AND s.id=target_purchase AND b.invoice_ninja_invoice_id IS NOT NULL FOR UPDATE OF s;
    IF NOT FOUND OR saved.status<>'draft' THEN RETURN NULL; END IF;
    IF saved.approved_at IS NOT NULL THEN
        IF (saved.invoice_ninja_vendor_id,saved.invoice_ninja_currency_id)=(verified_vendor,verified_currency) THEN RETURN saved.id; END IF;
        RETURN NULL;
    END IF;
    IF saved.export_claimed_at IS NOT NULL THEN RETURN NULL; END IF;
    UPDATE supplier_purchases SET approved_at=now(),approved_by=reviewer,
        invoice_ninja_vendor_id=verified_vendor,invoice_ninja_currency_id=verified_currency WHERE id=target_purchase;
    INSERT INTO audit_log(deal_id,actor,action,input)
    VALUES(target_deal,reviewer,'supplier_purchase_approved',jsonb_build_object('supplier_purchase_id',target_purchase));
    RETURN target_purchase;
END
$$;

REVOKE EXECUTE ON FUNCTION aviation.panel_quote_document(bigint,bigint), aviation.map_panel_quote_client(bigint,bigint,text,text),
    aviation.mark_panel_quote_sent(bigint,bigint,text,text), aviation.record_panel_buyer_po(bigint,bigint,text,text,text),
    aviation.panel_deal_orders(bigint), aviation.approve_panel_supplier_purchase(bigint,bigint,text,text,text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname='aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_quote_document(bigint,bigint), aviation.map_panel_quote_client(bigint,bigint,text,text),
            aviation.mark_panel_quote_sent(bigint,bigint,text,text), aviation.record_panel_buyer_po(bigint,bigint,text,text,text),
            aviation.panel_deal_orders(bigint), aviation.approve_panel_supplier_purchase(bigint,bigint,text,text,text) TO aviation_quote;
    END IF;
END
$$;

CREATE TABLE aviation.deal_fulfillment (
    deal_id bigint PRIMARY KEY REFERENCES aviation.deals,
    acknowledgment text,
    shipment_reference text,
    delivery_reference text,
    certificate_reference text,
    supplier_bill_reference text,
    buyer_payment_reference text
);

CREATE FUNCTION aviation.panel_fulfillment(target_deal bigint)
RETURNS SETOF aviation.deal_fulfillment
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT f.* FROM deal_fulfillment f WHERE f.deal_id=target_deal;
$$;

CREATE FUNCTION aviation.save_panel_fulfillment(target_deal bigint, fields jsonb, reviewer text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE current_state deal_status;
DECLARE prior deal_fulfillment%ROWTYPE;
DECLARE acknowledgment text := nullif(btrim(fields->>'acknowledgment'),'');
DECLARE shipment text := nullif(btrim(fields->>'shipment_reference'),'');
DECLARE delivery text := nullif(btrim(fields->>'delivery_reference'),'');
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$'
        OR coalesce(jsonb_typeof(fields),'')<>'object'
        OR EXISTS (SELECT FROM jsonb_each_text(fields) WHERE length(value)>160) THEN RETURN NULL; END IF;
    SELECT status INTO current_state FROM deals WHERE id=target_deal FOR UPDATE;
    IF NOT FOUND OR current_state NOT IN ('po_received','shipping','delivered') THEN RETURN NULL; END IF;
    IF NOT EXISTS (SELECT FROM aviation.panel_deal_orders(target_deal)
        WHERE purchase_order_id IS NOT NULL AND invoice_id IS NOT NULL) THEN RETURN NULL; END IF;
    SELECT * INTO prior FROM deal_fulfillment WHERE deal_id=target_deal;
    IF (shipment IS NOT NULL AND acknowledgment IS NULL)
        OR (delivery IS NOT NULL AND shipment IS NULL)
        OR (prior.shipment_reference IS NOT NULL AND shipment IS NULL)
        OR (prior.delivery_reference IS NOT NULL AND delivery IS NULL) THEN RETURN NULL; END IF;
    INSERT INTO deal_fulfillment VALUES (target_deal,acknowledgment,shipment,delivery,
        nullif(btrim(fields->>'certificate_reference'),''),nullif(btrim(fields->>'supplier_bill_reference'),''),
        nullif(btrim(fields->>'buyer_payment_reference'),''))
    ON CONFLICT (deal_id) DO UPDATE SET acknowledgment=excluded.acknowledgment,
        shipment_reference=excluded.shipment_reference,delivery_reference=excluded.delivery_reference,
        certificate_reference=excluded.certificate_reference,supplier_bill_reference=excluded.supplier_bill_reference,
        buyer_payment_reference=excluded.buyer_payment_reference;
    IF current_state='po_received' AND shipment IS NOT NULL THEN
        UPDATE deals SET status='shipping' WHERE id=target_deal;
    END IF;
    IF current_state<>'delivered' AND delivery IS NOT NULL THEN
        UPDATE deals SET status='delivered' WHERE id=target_deal;
    END IF;
    INSERT INTO audit_log(deal_id,actor,action,input)
    VALUES(target_deal,reviewer,'fulfillment_updated',
        jsonb_build_object('shipment_recorded',shipment IS NOT NULL,'delivery_recorded',delivery IS NOT NULL));
    RETURN target_deal;
END
$$;

REVOKE EXECUTE ON FUNCTION aviation.panel_fulfillment(bigint), aviation.save_panel_fulfillment(bigint,jsonb,text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname='aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_fulfillment(bigint),
            aviation.save_panel_fulfillment(bigint,jsonb,text) TO aviation_quote;
    END IF;
END
$$;

CREATE FUNCTION aviation.lock_panel_rfq_registration(target_deal bigint, target_rfq bigint)
RETURNS TABLE (company text, email text, vendor_id text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE supplier rfqs%ROWTYPE;
DECLARE contact contacts%ROWTYPE;
BEGIN
    PERFORM 1 FROM deals WHERE id=target_deal AND status='sourcing' FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    SELECT * INTO supplier FROM rfqs WHERE id=target_rfq AND deal_id=target_deal FOR UPDATE;
    IF NOT FOUND OR supplier.status<>'draft' OR supplier.sent_at IS NOT NULL
        OR supplier.invoice_ninja_export_claimed_at IS NOT NULL THEN RETURN; END IF;
    IF NOT EXISTS (SELECT FROM aviation.panel_supplier_listings(target_deal) l
        WHERE l.rfq_id=target_rfq AND l.part_matches AND l.condition_matches AND l.quantity_covers) THEN RETURN; END IF;
    SELECT * INTO STRICT contact FROM contacts c WHERE c.id=supplier.supplier_id AND c.type='supplier';
    PERFORM pg_advisory_xact_lock(hashtextextended(contact.email,70291));
    RETURN QUERY SELECT contact.company,contact.email,supplier.invoice_ninja_vendor_id;
END
$$;
REVOKE EXECUTE ON FUNCTION aviation.lock_panel_rfq_registration(bigint,bigint) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname='aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.lock_panel_rfq_registration(bigint,bigint) TO aviation_quote;
    END IF;
END
$$;
