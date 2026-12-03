BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    deal deals%ROWTYPE;
    previous deal_status;
    next deal_status;
    expected text[];
BEGIN
    SELECT * INTO STRICT deal FROM deals
    WHERE source = 'fixture' AND source_request_id = 'request-001';
    ASSERT (SELECT count(*) FROM email_messages WHERE deal_id = deal.id) = 1;
    ASSERT (SELECT count(*) FROM rfqs WHERE deal_id = deal.id) = 1;

    FOREACH previous IN ARRAY enum_range(NULL::deal_status) LOOP
        expected := CASE previous
            WHEN 'new' THEN ARRAY['needs_review','sourcing','lost','cancelled']
            WHEN 'needs_review' THEN ARRAY['sourcing','lost','cancelled']
            WHEN 'sourcing' THEN ARRAY['needs_review','rfq_sent','lost','cancelled']
            WHEN 'rfq_sent' THEN ARRAY['needs_review','sourcing','quotes_received','lost','cancelled']
            WHEN 'quotes_received' THEN ARRAY['needs_review','quoted','lost','cancelled']
            WHEN 'quoted' THEN ARRAY['needs_review','po_received','lost','cancelled']
            WHEN 'po_received' THEN ARRAY['shipping','cancelled']
            WHEN 'shipping' THEN ARRAY['delivered','cancelled']
            ELSE ARRAY[]::text[]
        END;
        FOREACH next IN ARRAY enum_range(NULL::deal_status) LOOP
            ASSERT deal_transition_allowed(previous, next) = (next::text = ANY(expected)),
                format('Unexpected transition result for %s -> %s', previous, next);
        END LOOP;
    END LOOP;

    BEGIN
        UPDATE deals SET status = 'quoted' WHERE id = deal.id;
        RAISE EXCEPTION 'Skipped stage accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO deals (buyer_id, part_id, qty, source, source_request_id, status)
        VALUES (deal.buyer_id, deal.part_id, 1, 'fixture', 'invalid', 'delivered');
        RAISE EXCEPTION 'Invalid initial stage accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO deals (buyer_id, part_id, qty, source, source_request_id)
        VALUES (deal.buyer_id, deal.part_id, 1, deal.source, deal.source_request_id);
        RAISE EXCEPTION 'Duplicate request accepted';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;

    FOREACH next IN ARRAY ARRAY[
        'needs_review', 'sourcing', 'rfq_sent', 'quotes_received', 'quoted',
        'po_received'
    ]::deal_status[] LOOP
        UPDATE deals SET status = next WHERE id = deal.id;
    END LOOP;
    BEGIN
        UPDATE deals SET status = 'shipping' WHERE id = deal.id;
        RAISE EXCEPTION 'Shipping without evidence accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    UPDATE deals SET status = 'cancelled', aog = true WHERE id = deal.id;
    BEGIN
        UPDATE deals SET status = 'shipping' WHERE id = deal.id;
        RAISE EXCEPTION 'Terminal deal reopened';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END
$$;
ROLLBACK;
