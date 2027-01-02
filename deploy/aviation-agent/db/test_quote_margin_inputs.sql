BEGIN;
CREATE TEMP TABLE quote_margin_fixture (payload jsonb);
DO $$
DECLARE
    buyer bigint;
    supplier bigint;
    part bigint;
    deal bigint;
    rfq bigint;
    quote bigint;
    rate bigint;
    approved_rule bigint;
    result jsonb;
    calculation jsonb;
    original aviation.customer_quotes;
    revised aviation.customer_quotes;
    po bigint;
    supplier_purchase bigint;
    ingested_quote bigint;
BEGIN
    INSERT INTO aviation.contacts (company,email,type)
    VALUES ('Quote Buyer','quote-buyer@example.test','buyer') RETURNING id INTO buyer;
    INSERT INTO aviation.contacts (company,email,type)
    VALUES ('Quote Supplier','quote-supplier@example.test','supplier') RETURNING id INTO supplier;
    INSERT INTO aviation.parts (part_number) VALUES ('QUOTETEST1') RETURNING id INTO part;
    INSERT INTO aviation.deals (buyer_id,part_id,qty,condition,certs_required,source,source_request_id)
    VALUES (buyer,part,2,'NE',ARRAY['CoC'],'test','quote-margin-inputs') RETURNING id INTO deal;
    INSERT INTO aviation.rfqs (deal_id,supplier_id,status,sent_at)
    VALUES (deal,supplier,'sent',now()) RETURNING id INTO rfq;
    INSERT INTO aviation.email_messages (gmail_id,thread_id) VALUES ('quote-margin-fixture','quote-fixture-thread');
    INSERT INTO aviation.supplier_quotes (rfq_id,price,currency,condition,certs_offered,moq,valid_until,raw_email_id,confidence)
    VALUES (rfq,100,'EUR','ne',ARRAY['CoC'],1,now()+interval '1 day','quote-margin-fixture',0.95)
    RETURNING id INTO quote;
    INSERT INTO aviation.exchange_rates (base,quote,rate,observed_at,source)
    VALUES ('EUR','USD',1.25,now(),'fixture') RETURNING id INTO rate;
    INSERT INTO aviation.margin_rules (currency,margin_rate,handling_fee,freight_fee,approved)
    VALUES ('USD',0.20,10,2.25,true) RETURNING id INTO approved_rule;
    INSERT INTO aviation.margin_rules (currency,margin_rate,buyer_id)
    VALUES ('USD',0.95,buyer);

    ASSERT aviation.quote_margin_input(deal,quote,'USD',2,rate) IS NULL;
    UPDATE aviation.deals SET status='sourcing' WHERE id=deal;
    UPDATE aviation.deals SET status='rfq_sent' WHERE id=deal;
    UPDATE aviation.deals SET status='quotes_received' WHERE id=deal;

    result := aviation.quote_margin_input(deal,quote,'USD',2,rate);
    ASSERT result IS NOT NULL;
    ASSERT jsonb_array_length(result->'rules') = 1;
    ASSERT (result->'rules'->0->>'id')::bigint = approved_rule;
    ASSERT result->>'unit_cost' = '100';
    ASSERT aviation.quote_margin_input(deal,quote,'USD',2,NULL) IS NULL;
    ASSERT aviation.quote_margin_input(deal,quote,'GBP',2,rate) IS NULL;
    INSERT INTO quote_margin_fixture VALUES (result);

    calculation := jsonb_build_object('currency','USD','rule_id',approved_rule,'exchange_rate_id',rate,
        'cost','262.25','price','327.82','margin','65.57');
    original := aviation.record_customer_quote(deal,quote,'quote-fixture-v1',calculation);
    ASSERT original.version = 1 AND original.price = 327.82;
    ASSERT original.id = (aviation.record_customer_quote(deal,quote,'quote-fixture-v1',calculation)).id;
    BEGIN
        PERFORM aviation.record_customer_quote(deal,quote,'quote-fixture-v1',
            calculation || '{"price":"330.00","margin":"67.75"}');
        RAISE EXCEPTION 'Expected reused request key rejection';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    revised := aviation.record_customer_quote(deal,quote,'quote-fixture-v2',
        calculation || '{"price":"330.00","margin":"67.75"}');
    ASSERT revised.version = 2;
    ASSERT (SELECT price FROM aviation.customer_quotes WHERE id=original.id) = 327.82;
    ASSERT (SELECT count(*) FROM aviation.audit_log WHERE deal_id=deal AND action='customer_quote_draft') = 2;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_customer_quote_export(original.id));
    ASSERT NOT EXISTS (SELECT FROM aviation.customer_quote_export_input(original.id));
    UPDATE aviation.customer_quotes SET export_approved_at=now(),export_approved_by='fixture reviewer'
    WHERE id IN (original.id,revised.id);
    ASSERT NOT EXISTS (SELECT FROM aviation.customer_quote_export_input(original.id));
    INSERT INTO aviation.invoice_ninja_clients (buyer_id,currency,client_id,currency_id,approved_at)
    VALUES (buyer,'USD',NULL,'1',now());
    ASSERT aviation.claim_invoice_ninja_client(buyer,'USD');
    ASSERT NOT aviation.claim_invoice_ninja_client(buyer,'USD');
    ASSERT aviation.record_invoice_ninja_client(buyer,'USD','fixtureClient') = buyer;
    ASSERT aviation.record_invoice_ninja_client(buyer,'USD','differentClient') IS NULL;
    ASSERT (SELECT (client_id, condition) FROM aviation.customer_quote_export_input(original.id)) = ('fixtureClient'::text, 'NE'::text);
    ASSERT NOT aviation.claim_customer_quote_gmail(original.id);
    ASSERT (SELECT quote_number FROM aviation.claim_customer_quote_export(original.id))
        = 'FI-' || deal || '-V1';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_customer_quote_export(original.id));
    ASSERT aviation.record_customer_quote_export(original.id,'invoice-fixture-v1') = original.id;
    ASSERT aviation.record_customer_quote_export(original.id,'invoice-fixture-v1') = original.id;
    ASSERT aviation.record_customer_quote_export(original.id,'invoice-conflict') IS NULL;
    ASSERT aviation.claim_customer_quote_gmail(original.id);
    ASSERT NOT aviation.claim_customer_quote_gmail(original.id);
    ASSERT aviation.record_customer_quote_gmail(original.id,'r-fixture-v1') = original.id;
    ASSERT aviation.record_customer_quote_gmail(original.id,'r-fixture-v1') = original.id;
    ASSERT aviation.record_customer_quote_gmail(original.id,'r-conflict') IS NULL;
    ASSERT (SELECT count(*) FROM aviation.approvals WHERE deal_id=deal AND message_type='customer_quote') = 1;
    ASSERT (SELECT quote_number FROM aviation.claim_customer_quote_export(revised.id))
        = 'FI-' || deal || '-V2';

    UPDATE aviation.supplier_quotes SET moq=3 WHERE id=quote;
    ASSERT aviation.quote_margin_input(deal,quote,'USD',2,rate) IS NULL;
    UPDATE aviation.supplier_quotes SET moq=1, valid_until=now()-interval '1 day' WHERE id=quote;
    ASSERT aviation.quote_margin_input(deal,quote,'USD',2,rate) IS NULL, 'an expired offer is not priced';
    UPDATE aviation.supplier_quotes SET valid_until=NULL WHERE id=quote;
    ASSERT aviation.quote_margin_input(deal,quote,'USD',2,rate) IS NOT NULL, '066: no stated validity is still priced';
    UPDATE aviation.supplier_quotes SET valid_until=now()+interval '1 day', certs_offered='{}' WHERE id=quote;
    ASSERT aviation.quote_margin_input(deal,quote,'USD',2,rate) IS NULL;

    ASSERT NOT EXISTS (SELECT FROM aviation.record_verified_supplier_quote(
        rfq,'quote-missing-fixture','quote-fixture-thread','unverified@example.test',
        '{"certs_offered":[],"confidence":"0","review_reasons":["moq"]}'));
    SELECT quote_id INTO STRICT ingested_quote FROM aviation.record_verified_supplier_quote(
        rfq,'quote-missing-fixture','quote-fixture-thread','quote-supplier@example.test',
        '{"certs_offered":[],"confidence":"0","review_reasons":["moq"]}');
    ASSERT (SELECT needs_review FROM aviation.record_verified_supplier_quote(
        rfq,'quote-missing-fixture','quote-fixture-thread','quote-supplier@example.test',
        '{"certs_offered":[],"confidence":"0","review_reasons":["moq"]}'));
    ASSERT (SELECT quote_id FROM aviation.record_verified_supplier_quote(
        rfq,'quote-missing-fixture','quote-fixture-thread','quote-supplier@example.test',
        '{"certs_offered":[],"confidence":"0","review_reasons":["moq"]}')) = ingested_quote;

    ASSERT aviation.record_panel_buyer_po(deal,original.id,'PO-001','po-fixture-gmail','admin:7') IS NULL;
    ASSERT aviation.map_panel_quote_client(deal,original.id,'fixtureClient','1') = buyer;
    ASSERT aviation.map_panel_quote_client(deal,original.id,'wrongClient','1') IS NULL;
    ASSERT aviation.mark_panel_quote_sent(deal,original.id,'wrongQuote','admin:7') IS NULL;
    ASSERT aviation.mark_panel_quote_sent(deal,original.id,'invoice-fixture-v1','admin:7') = original.id;
    po := aviation.record_panel_buyer_po(deal,original.id,'PO-001','po-fixture-gmail','admin:7');
    ASSERT po IS NOT NULL;
    ASSERT aviation.record_panel_buyer_po(deal,original.id,'PO-001','po-fixture-gmail','admin:7') = po;
    ASSERT aviation.record_panel_buyer_po(deal,original.id,'PO-002','po-fixture-gmail','admin:7') IS NULL;
    ASSERT (SELECT invoice_ninja_quote_id FROM aviation.claim_verified_buyer_po(po)) = 'invoice-fixture-v1';
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_verified_buyer_po(po));
    ASSERT aviation.complete_verified_buyer_po(po,'fixtureInvoice') = deal;
    ASSERT aviation.complete_verified_buyer_po(po,'fixtureInvoice') = deal;
    ASSERT (SELECT invoice_ninja_invoice_id FROM aviation.claim_verified_buyer_po(po)) = 'fixtureInvoice';
    ASSERT (SELECT status FROM aviation.deals WHERE id=deal) = 'po_received';
    ASSERT (SELECT count(*) FROM aviation.supplier_purchases WHERE buyer_purchase_order_id=po) = 1;
    ASSERT (SELECT currency FROM aviation.supplier_purchases WHERE buyer_purchase_order_id=po) = 'EUR';
    SELECT id INTO STRICT supplier_purchase FROM aviation.supplier_purchases WHERE buyer_purchase_order_id=po;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_purchase_export(supplier_purchase));
    ASSERT aviation.approve_panel_supplier_purchase(deal,supplier_purchase,'fixtureVendor','2','admin:7') = supplier_purchase;
    ASSERT aviation.approve_panel_supplier_purchase(deal,supplier_purchase,'wrongVendor','2','admin:7') IS NULL;
    ASSERT (SELECT purchase_number FROM aviation.claim_supplier_purchase_export(supplier_purchase))
        = 'FI-SPO-' || supplier_purchase;
    ASSERT NOT EXISTS (SELECT FROM aviation.claim_supplier_purchase_export(supplier_purchase));
    ASSERT aviation.record_supplier_purchase_export(supplier_purchase, 'fixtureSupplierPO') = supplier_purchase;
    ASSERT aviation.record_supplier_purchase_export(supplier_purchase, 'differentPO') IS NULL;
    ASSERT (SELECT external_id FROM aviation.claim_supplier_purchase_export(supplier_purchase)) = 'fixtureSupplierPO';
    ASSERT (SELECT invoice_id FROM aviation.panel_deal_orders(deal)) = 'fixtureInvoice';
    ASSERT (SELECT purchase_order_id FROM aviation.panel_deal_orders(deal)) = 'fixtureSupplierPO';
END
$$;
SELECT payload FROM quote_margin_fixture;
ROLLBACK;
