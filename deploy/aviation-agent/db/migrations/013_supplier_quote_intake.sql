ALTER TABLE aviation.supplier_quotes
    ADD COLUMN review_reasons text[] NOT NULL DEFAULT '{}';

CREATE FUNCTION aviation.record_verified_supplier_quote(
    target_rfq bigint, message_id text, message_thread text, sender_email text, parsed jsonb
) RETURNS TABLE (quote_id bigint, needs_review boolean)
LANGUAGE plpgsql
SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    linked_deal bigint;
    stored supplier_quotes%ROWTYPE;
    reasons text[];
BEGIN
    SELECT r.deal_id INTO linked_deal FROM rfqs r JOIN contacts c ON c.id = r.supplier_id
    WHERE r.id = target_rfq AND r.sent_at IS NOT NULL AND r.status IN ('sent', 'quoted')
      AND c.type = 'supplier' AND c.email = lower(btrim(sender_email));
    IF linked_deal IS NULL THEN RETURN; END IF;

    PERFORM id FROM deals WHERE id = linked_deal FOR UPDATE;
    SELECT * INTO stored FROM supplier_quotes WHERE rfq_id = target_rfq AND raw_email_id = message_id;
    IF FOUND THEN
        RETURN QUERY SELECT stored.id, cardinality(stored.review_reasons) > 0;
        RETURN;
    END IF;

    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id)
    VALUES (message_id, message_thread, 'supplier_quote', linked_deal)
    ON CONFLICT (gmail_id) DO NOTHING;
    UPDATE email_messages SET deal_id = linked_deal
    WHERE gmail_id = message_id AND thread_id = message_thread AND category = 'supplier_quote' AND deal_id IS NULL;
    IF NOT EXISTS (
        SELECT 1 FROM email_messages WHERE gmail_id = message_id AND thread_id = message_thread
          AND category = 'supplier_quote' AND (deal_id IS NULL OR deal_id = linked_deal)
    ) OR EXISTS (SELECT 1 FROM supplier_quotes WHERE raw_email_id = message_id) THEN
        RETURN;
    END IF;

    reasons := ARRAY(SELECT jsonb_array_elements_text(parsed->'review_reasons'));
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, certs_offered, moq,
        valid_until, raw_email_id, confidence, review_reasons)
    VALUES (target_rfq, (parsed->>'price')::numeric, upper(parsed->>'currency'), parsed->>'condition',
        ARRAY(SELECT jsonb_array_elements_text(parsed->'certs_offered')), (parsed->>'moq')::integer,
        (parsed->>'valid_until')::timestamptz, message_id, (parsed->>'confidence')::numeric, reasons)
    RETURNING * INTO stored;

    IF cardinality(reasons) = 0 THEN
        UPDATE deals SET status = 'quotes_received' WHERE id = linked_deal AND status = 'rfq_sent';
        UPDATE rfqs SET status = 'quoted' WHERE id = target_rfq AND status = 'sent';
    END IF;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (linked_deal, 'quote', 'supplier_quote_ingested', jsonb_build_object('gmail_id', message_id),
        jsonb_build_object('quote_id', stored.id, 'review_reasons', reasons));
    RETURN QUERY SELECT stored.id, cardinality(reasons) > 0;
END
$$;

REVOKE EXECUTE ON FUNCTION aviation.record_verified_supplier_quote(bigint, text, text, text, jsonb) FROM PUBLIC;
