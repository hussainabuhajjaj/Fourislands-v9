ALTER TABLE aviation.rfqs
    ADD COLUMN invoice_ninja_vendor_id text CHECK (invoice_ninja_vendor_id ~ '^[A-Za-z0-9_-]{1,128}$'),
    ADD COLUMN invoice_ninja_export_claimed_at timestamptz,
    ADD COLUMN invoice_ninja_rfq_id text UNIQUE CHECK (invoice_ninja_rfq_id ~ '^[A-Za-z0-9_-]{1,128}$');

CREATE FUNCTION aviation.claim_supplier_rfq_export(target_rfq bigint)
RETURNS TABLE (vendor_id text, rfq_number text, part_number text, quantity integer, requirements text, external_id text)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    rfq rfqs%ROWTYPE;
BEGIN
    SELECT * INTO rfq FROM rfqs WHERE id = target_rfq FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    IF rfq.invoice_ninja_rfq_id IS NOT NULL THEN
        RETURN QUERY SELECT NULL::text, NULL::text, NULL::text, NULL::integer, NULL::text, rfq.invoice_ninja_rfq_id;
        RETURN;
    END IF;
    IF rfq.invoice_ninja_vendor_id IS NULL OR rfq.invoice_ninja_export_claimed_at IS NOT NULL
        OR rfq.status <> 'draft' OR rfq.sent_at IS NOT NULL THEN RETURN; END IF;

    RETURN QUERY
    SELECT rfq.invoice_ninja_vendor_id, 'FI-RFQ-' || rfq.id, coalesce(p.aliases[1], p.part_number), d.qty,
        concat_ws(E'\n', 'Condition: ' || d.condition,
            CASE WHEN cardinality(d.certs_required) > 0
                THEN 'Required certificates: ' || array_to_string(d.certs_required, ', ') END,
            'Needed by (UTC): ' || to_char(d.deadline AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI'),
            'Please include unit price and currency, availability, lead time, traceability, minimum order, and quote validity.'),
        NULL::text
    FROM deals d JOIN parts p ON p.id = d.part_id
    WHERE d.id = rfq.deal_id AND d.status = 'sourcing' AND d.qty > 0;
    IF FOUND THEN UPDATE rfqs SET invoice_ninja_export_claimed_at = now() WHERE id = target_rfq; END IF;
END
$$;

CREATE FUNCTION aviation.record_supplier_rfq_export(target_rfq bigint, external_id text)
RETURNS bigint
LANGUAGE sql SECURITY DEFINER
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    UPDATE rfqs SET invoice_ninja_rfq_id = external_id
    WHERE id = target_rfq AND invoice_ninja_export_claimed_at IS NOT NULL
      AND external_id ~ '^[A-Za-z0-9_-]{1,128}$'
      AND (invoice_ninja_rfq_id IS NULL OR invoice_ninja_rfq_id = external_id)
    RETURNING id;
$$;

REVOKE EXECUTE ON FUNCTION aviation.claim_supplier_rfq_export(bigint) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION aviation.record_supplier_rfq_export(bigint, text) FROM PUBLIC;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.claim_supplier_rfq_export(bigint),
            aviation.record_supplier_rfq_export(bigint, text) TO aviation_quote;
    END IF;
END
$$;
