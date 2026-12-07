CREATE FUNCTION aviation.panel_rfq_vendor(target_deal bigint, target_rfq bigint, verified_vendor text)
RETURNS TABLE (supplier_email text, external_id text, export_in_progress boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    rfq rfqs%ROWTYPE;
    email text;
BEGIN
    IF verified_vendor IS NOT NULL THEN
        IF verified_vendor !~ '^[A-Za-z0-9_-]{1,128}$' THEN RETURN; END IF;
        PERFORM 1 FROM deals WHERE id=target_deal AND status='sourcing' FOR UPDATE;
        IF NOT FOUND THEN RETURN; END IF;
        SELECT * INTO rfq FROM rfqs WHERE id=target_rfq AND deal_id=target_deal FOR UPDATE;
    ELSE
        SELECT * INTO rfq FROM rfqs WHERE id=target_rfq AND deal_id=target_deal;
    END IF;
    IF NOT FOUND THEN RETURN; END IF;
    SELECT c.email INTO email FROM contacts c WHERE c.id=rfq.supplier_id AND c.type='supplier';
    IF NOT FOUND THEN RETURN; END IF;

    IF verified_vendor IS NOT NULL THEN
        IF rfq.status<>'draft' OR rfq.sent_at IS NOT NULL OR rfq.invoice_ninja_export_claimed_at IS NOT NULL
            OR (rfq.invoice_ninja_vendor_id IS NOT NULL AND rfq.invoice_ninja_vendor_id<>verified_vendor)
            OR NOT EXISTS (SELECT FROM aviation.panel_supplier_listings(target_deal) l
                WHERE l.rfq_id=target_rfq AND l.part_matches AND l.condition_matches AND l.quantity_covers)
        THEN RETURN; END IF;
        UPDATE rfqs SET invoice_ninja_vendor_id=verified_vendor WHERE id=target_rfq;
    END IF;

    RETURN QUERY SELECT email, rfq.invoice_ninja_rfq_id,
        rfq.invoice_ninja_export_claimed_at IS NOT NULL AND rfq.invoice_ninja_rfq_id IS NULL;
END
$$;

REVOKE EXECUTE ON FUNCTION aviation.panel_rfq_vendor(bigint,bigint,text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname='aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_rfq_vendor(bigint,bigint,text) TO aviation_quote;
    END IF;
END
$$;
