ALTER TABLE aviation.supplier_purchases
    ADD COLUMN approved_at timestamptz,
    ADD COLUMN approved_by text CHECK (btrim(approved_by) <> ''),
    ADD COLUMN invoice_ninja_vendor_id text CHECK (invoice_ninja_vendor_id ~ '^[A-Za-z0-9_-]{1,128}$'),
    ADD COLUMN invoice_ninja_currency_id text CHECK (invoice_ninja_currency_id ~ '^[1-9][0-9]*$'),
    ADD COLUMN export_claimed_at timestamptz,
    ADD COLUMN invoice_ninja_purchase_order_id text UNIQUE
        CHECK (invoice_ninja_purchase_order_id ~ '^[A-Za-z0-9_-]{1,128}$'),
    ADD CHECK (approved_at IS NULL OR (approved_by IS NOT NULL
        AND invoice_ninja_vendor_id IS NOT NULL AND invoice_ninja_currency_id IS NOT NULL));

CREATE FUNCTION aviation.claim_supplier_purchase_export(target_purchase bigint)
RETURNS TABLE (vendor_id text, currency_id text, purchase_number text, part_number text,
    quantity integer, unit_cost text, external_id text)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    purchase supplier_purchases%ROWTYPE;
    buyer_po buyer_purchase_orders%ROWTYPE;
    display_part text;
BEGIN
    SELECT * INTO purchase FROM supplier_purchases s WHERE s.id = target_purchase FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    IF purchase.invoice_ninja_purchase_order_id IS NOT NULL THEN
        RETURN QUERY SELECT NULL::text, NULL::text, NULL::text, NULL::text,
            NULL::integer, NULL::text, purchase.invoice_ninja_purchase_order_id;
        RETURN;
    END IF;
    IF purchase.approved_at IS NULL OR purchase.export_claimed_at IS NOT NULL OR purchase.status <> 'draft' THEN
        RETURN;
    END IF;
    SELECT * INTO STRICT buyer_po FROM buyer_purchase_orders WHERE id = purchase.buyer_purchase_order_id;
    SELECT coalesce(p.aliases[1], p.part_number) INTO display_part
    FROM deals d JOIN parts p ON p.id = d.part_id
    WHERE d.id = buyer_po.deal_id AND d.status = 'po_received';
    IF display_part IS NULL OR buyer_po.invoice_ninja_invoice_id IS NULL THEN RETURN; END IF;

    UPDATE supplier_purchases SET export_claimed_at = now() WHERE id = target_purchase;
    RETURN QUERY SELECT purchase.invoice_ninja_vendor_id, purchase.invoice_ninja_currency_id,
        'FI-SPO-' || purchase.id, display_part, purchase.quantity, purchase.unit_cost::text, NULL::text;
END
$$;

CREATE FUNCTION aviation.record_supplier_purchase_export(target_purchase bigint, external_id text)
RETURNS bigint
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    UPDATE supplier_purchases
    SET invoice_ninja_purchase_order_id = external_id
    WHERE id = target_purchase AND export_claimed_at IS NOT NULL
      AND external_id ~ '^[A-Za-z0-9_-]{1,128}$'
      AND (invoice_ninja_purchase_order_id IS NULL OR invoice_ninja_purchase_order_id = external_id)
    RETURNING id;
$$;

REVOKE EXECUTE ON FUNCTION aviation.claim_supplier_purchase_export(bigint) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION aviation.record_supplier_purchase_export(bigint, text) FROM PUBLIC;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.claim_supplier_purchase_export(bigint),
            aviation.record_supplier_purchase_export(bigint, text) TO aviation_quote;
    END IF;
END
$$;
