CREATE TABLE aviation.buyer_purchase_orders (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    deal_id bigint NOT NULL UNIQUE REFERENCES aviation.deals,
    customer_quote_id bigint NOT NULL UNIQUE REFERENCES aviation.customer_quotes,
    gmail_id text NOT NULL UNIQUE CHECK (btrim(gmail_id) <> ''),
    po_number text NOT NULL CHECK (btrim(po_number) <> ''),
    verified_by text NOT NULL CHECK (btrim(verified_by) <> ''),
    verified_at timestamptz NOT NULL DEFAULT now(),
    conversion_claimed_at timestamptz,
    invoice_ninja_invoice_id text UNIQUE
);

CREATE TABLE aviation.supplier_purchases (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    buyer_purchase_order_id bigint NOT NULL UNIQUE REFERENCES aviation.buyer_purchase_orders,
    supplier_quote_id bigint NOT NULL REFERENCES aviation.supplier_quotes,
    supplier_id bigint NOT NULL REFERENCES aviation.contacts,
    quantity integer NOT NULL CHECK (quantity > 0),
    unit_cost numeric NOT NULL CHECK (unit_cost >= 0),
    currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    status text NOT NULL DEFAULT 'draft'
);

CREATE FUNCTION aviation.claim_verified_buyer_po(target_po bigint)
RETURNS TABLE (
    invoice_ninja_quote_id text, invoice_ninja_invoice_id text, quote_number text,
    client_id text, price text, deal_id bigint
)
LANGUAGE plpgsql
SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    po buyer_purchase_orders%ROWTYPE;
    accepted customer_quotes%ROWTYPE;
    mapped_client text;
BEGIN
    SELECT * INTO po FROM buyer_purchase_orders WHERE id = target_po FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    SELECT * INTO accepted FROM customer_quotes q WHERE q.id = po.customer_quote_id AND q.deal_id = po.deal_id;
    IF NOT FOUND THEN RETURN; END IF;
    IF po.invoice_ninja_invoice_id IS NOT NULL THEN
        RETURN QUERY SELECT accepted.invoice_ninja_quote_id, po.invoice_ninja_invoice_id,
                            NULL::text, NULL::text, NULL::text, po.deal_id;
        RETURN;
    END IF;
    SELECT m.client_id INTO mapped_client FROM invoice_ninja_clients m
    JOIN deals d ON d.buyer_id = m.buyer_id WHERE d.id = po.deal_id AND m.currency = accepted.currency;
    IF po.conversion_claimed_at IS NOT NULL OR accepted.status <> 'sent'
        OR accepted.invoice_ninja_quote_id IS NULL OR accepted.supplier_quote_id IS NULL
        OR mapped_client IS NULL
        OR NOT EXISTS (SELECT 1 FROM deals WHERE id = po.deal_id AND status = 'quoted') THEN
        RETURN;
    END IF;
    UPDATE buyer_purchase_orders SET conversion_claimed_at = now() WHERE id = target_po;
    RETURN QUERY SELECT accepted.invoice_ninja_quote_id, NULL::text,
        'FI-' || accepted.deal_id || '-V' || accepted.version, mapped_client, accepted.price::text, po.deal_id;
END
$$;

CREATE FUNCTION aviation.complete_verified_buyer_po(target_po bigint, external_invoice_id text)
RETURNS bigint
LANGUAGE plpgsql
SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    po buyer_purchase_orders%ROWTYPE;
    current_status deal_status;
BEGIN
    IF external_invoice_id IS NULL OR external_invoice_id !~ '^[A-Za-z0-9_-]{1,128}$' THEN
        RAISE EXCEPTION 'Invalid Invoice Ninja invoice ID' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO STRICT po FROM buyer_purchase_orders WHERE id = target_po FOR UPDATE;
    IF po.invoice_ninja_invoice_id = external_invoice_id THEN RETURN po.deal_id; END IF;
    IF po.conversion_claimed_at IS NULL OR po.invoice_ninja_invoice_id IS NOT NULL THEN
        RAISE EXCEPTION 'Purchase order conversion requires reconciliation' USING ERRCODE = '22023';
    END IF;
    SELECT status INTO STRICT current_status FROM deals WHERE id = po.deal_id FOR UPDATE;
    IF current_status <> 'quoted' THEN
        RAISE EXCEPTION 'Deal state changed during purchase order conversion' USING ERRCODE = '22023';
    END IF;

    INSERT INTO supplier_purchases (buyer_purchase_order_id, supplier_quote_id, supplier_id, quantity, unit_cost, currency)
    SELECT po.id, sq.id, rfq.supplier_id, d.qty, sq.price, sq.currency
    FROM customer_quotes q JOIN supplier_quotes sq ON sq.id = q.supplier_quote_id
    JOIN rfqs rfq ON rfq.id = sq.rfq_id AND rfq.deal_id = po.deal_id
    JOIN deals d ON d.id = po.deal_id
    WHERE q.id = po.customer_quote_id AND q.deal_id = po.deal_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier purchase details require review' USING ERRCODE = '22023';
    END IF;
    UPDATE buyer_purchase_orders SET invoice_ninja_invoice_id = external_invoice_id WHERE id = target_po;
    UPDATE deals SET status = 'po_received' WHERE id = po.deal_id;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (po.deal_id, po.verified_by, 'buyer_po_converted', jsonb_build_object('po_id', target_po),
        jsonb_build_object('invoice_ninja_invoice_id', external_invoice_id));
    RETURN po.deal_id;
END
$$;

REVOKE EXECUTE ON FUNCTION aviation.claim_verified_buyer_po(bigint) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION aviation.complete_verified_buyer_po(bigint, text) FROM PUBLIC;
