BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture_deal bigint;
    fixture_rfq rfqs%ROWTYPE;
    fixture_quote bigint;
    fixture_offer bigint;
    fixture_po bigint;
    stage deal_status;
    certificate bigint;
    kind text;
    part text;
    input jsonb;
    shipped jsonb := '{"acknowledgment":"FIX-ACK","shipment_reference":"FIX-TRACK"}';
    delivered jsonb := shipped || '{"delivery_reference":"FIX-POD"}';
BEGIN
    SELECT id INTO STRICT fixture_deal FROM deals
    WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT * INTO STRICT fixture_rfq FROM rfqs WHERE deal_id = fixture_deal;
    FOREACH stage IN ARRAY ARRAY['sourcing','rfq_sent','quotes_received','quoted','po_received']::deal_status[] LOOP
        UPDATE deals SET status = stage WHERE id = fixture_deal;
    END LOOP;
    INSERT INTO customer_quotes(deal_id, version, cost, margin, price, currency, status, export_approved_at, export_approved_by)
    VALUES (fixture_deal, 1, 80, 20, 100, 'USD', 'sent', now(), 'admin:1') RETURNING id INTO fixture_quote;
    INSERT INTO buyer_purchase_orders(deal_id, customer_quote_id, gmail_id, po_number, verified_by)
    VALUES (fixture_deal, fixture_quote, 'fixture-po-mail', 'FIX-BUYER-PO', 'admin:1') RETURNING id INTO fixture_po;
    INSERT INTO supplier_quotes(rfq_id, raw_email_id, confidence)
    VALUES (fixture_rfq.id, 'fixture-message-001', 1) RETURNING id INTO fixture_offer;
    INSERT INTO supplier_purchases(buyer_purchase_order_id, supplier_quote_id, supplier_id, quantity, unit_cost, currency)
    VALUES (fixture_po, fixture_offer, fixture_rfq.supplier_id, 2, 40, 'USD');

    ASSERT aviation.save_panel_fulfillment(fixture_deal, shipped, 'admin:1') IS NULL;
    UPDATE buyer_purchase_orders SET invoice_ninja_invoice_id = 'fixtureInvoice' WHERE id = fixture_po;
    ASSERT aviation.save_panel_fulfillment(fixture_deal, shipped, 'admin:1') IS NULL;
    UPDATE supplier_purchases SET invoice_ninja_purchase_order_id = 'fixtureSupplierPO' WHERE buyer_purchase_order_id = fixture_po;

    ASSERT aviation.save_panel_fulfillment(fixture_deal, '{"shipment_reference":"FIX-TRACK"}', 'admin:1') IS NULL;
    BEGIN
        PERFORM aviation.save_panel_fulfillment(fixture_deal, shipped, 'admin:1');
        RAISE EXCEPTION 'Missing checklist allowed shipment';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    ASSERT (SELECT status FROM deals WHERE id = fixture_deal) = 'po_received';
    ASSERT NOT EXISTS (SELECT FROM aviation.panel_fulfillment(fixture_deal));
    ASSERT EXISTS (SELECT FROM aviation.shipping_readiness(fixture_deal) WHERE issue LIKE '%approve the supplier PO');

    UPDATE deals SET certs_required=ARRAY['CoC'] WHERE id=fixture_deal;
    UPDATE supplier_purchases SET approved_at=now(),approved_by='admin:1',
        invoice_ninja_vendor_id='fixtureVendor',invoice_ninja_currency_id='1' WHERE buyer_purchase_order_id=fixture_po;
    ASSERT aviation.save_shipping_checklist(fixture_deal,'{"incoterm":"INVALID"}','admin:1') IS NULL;
    ASSERT aviation.save_shipping_checklist(fixture_deal,
        '{"ship_to":"Fixture destination","carrier":"Fixture carrier","incoterm":"DAP","payment_status":"approved_terms","payment_reference":"FIX-TERMS"}','admin:1') = fixture_deal;
    SELECT p.part_number INTO STRICT part FROM deals d JOIN parts p ON p.id=d.part_id WHERE d.id=fixture_deal;

    input := '{"type":"CoC","version":1,"reference":"expired","file_link":"https://docs.example.test/expired"}'
        || jsonb_build_object('certificate_part',part,'expires_on',current_date-1);
    ASSERT aviation.submit_shipping_document(fixture_deal,input || '{"file_link":"http://invalid.example.test/"}','admin:1') IS NULL;
    certificate := aviation.submit_shipping_document(fixture_deal,input,'admin:1');
    ASSERT certificate IS NOT NULL AND aviation.submit_shipping_document(fixture_deal,input,'admin:1') = certificate;
    ASSERT aviation.submit_shipping_document(fixture_deal,input || '{"reference":"conflict"}','admin:1') IS NULL;
    ASSERT aviation.review_shipping_document(fixture_deal,certificate,'approved','admin:1') IS NULL;
    ASSERT EXISTS (SELECT FROM aviation.shipping_readiness(fixture_deal) WHERE issue='CoC: expired');
    ASSERT aviation.review_shipping_document(fixture_deal,certificate,'rejected','admin:1') = certificate;

    input := '{"type":"CoC","version":2,"reference":"wrong part","file_link":"https://docs.example.test/wrong","certificate_part":"OTHER"}';
    certificate := aviation.submit_shipping_document(fixture_deal,input,'admin:1');
    ASSERT aviation.review_shipping_document(fixture_deal,certificate,'approved','admin:1') IS NULL;
    ASSERT EXISTS (SELECT FROM aviation.shipping_readiness(fixture_deal) WHERE issue='CoC: part mismatch');

    FOREACH kind IN ARRAY ARRAY['CoC','packing list','invoice'] LOOP
        input := jsonb_build_object('type',kind,'version',CASE WHEN kind='CoC' THEN 3 ELSE 1 END,
            'reference',kind,'certificate_part',part,'file_link','https://docs.example.test/current-' || replace(kind,' ','-'));
        certificate := aviation.submit_shipping_document(fixture_deal,input,'admin:1');
        ASSERT certificate IS NOT NULL;
        ASSERT EXISTS (SELECT FROM aviation.shipping_readiness(fixture_deal) WHERE issue=kind || ': pending');
        ASSERT aviation.review_shipping_document(fixture_deal,certificate,'approved','admin:1') = certificate;
        ASSERT aviation.review_shipping_document(fixture_deal,certificate,'approved','admin:1') = certificate;
        ASSERT aviation.review_shipping_document(fixture_deal,certificate,'rejected','admin:1') IS NULL;
    END LOOP;
    ASSERT NOT EXISTS (SELECT FROM aviation.shipping_readiness(fixture_deal));
    ASSERT (SELECT count(*) FROM aviation.panel_shipping_documents(fixture_deal)) = 5;
    ASSERT (SELECT count(*) FROM aviation.panel_deal_timeline(fixture_deal,'document',0)) = 5;
    ASSERT NOT EXISTS (SELECT FROM aviation.panel_deal_timeline(fixture_deal,'document',50));
    BEGIN
        PERFORM aviation.save_panel_fulfillment(fixture_deal, shipped || '{"certificate_reference":"unknown"}','admin:1');
        RAISE EXCEPTION 'Invalid certificate reference allowed shipment';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
    ASSERT aviation.save_panel_fulfillment(fixture_deal, shipped, 'admin:1') = fixture_deal;
    ASSERT (SELECT status FROM deals WHERE id = fixture_deal) = 'shipping';
    ASSERT aviation.save_panel_fulfillment(fixture_deal, delivered, 'admin:1') = fixture_deal;
    ASSERT (SELECT status FROM deals WHERE id = fixture_deal) = 'delivered';
    ASSERT aviation.save_panel_fulfillment(fixture_deal, delivered, 'admin:1') = fixture_deal;
    ASSERT aviation.save_panel_fulfillment(fixture_deal, shipped, 'admin:1') IS NULL;
    ASSERT (SELECT delivery_reference FROM aviation.panel_fulfillment(fixture_deal)) = 'FIX-POD';
    ASSERT (SELECT status FROM shipments WHERE deal_id=fixture_deal) = 'delivered';
    ASSERT (SELECT count(*) FROM audit_log WHERE deal_id=fixture_deal AND action='tracking_event') = 2;
END
$$;

ROLLBACK;
