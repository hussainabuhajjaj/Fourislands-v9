-- 075: companies the finder could not use are listed on the deal until they are added.
BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    deal bigint;
    search bigint;
BEGIN
    SELECT id INTO STRICT deal FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    INSERT INTO supplier_searches (deal_id, requested_by, status, claimed_at) VALUES (deal, 'admin:1', 'claimed', now()) RETURNING id INTO search;
    ASSERT aviation.record_supplier_leads(search, '[
        {"company":"Lead Co","source_url":"https://lead.test/p","website":"lead.test","reason":"no sales email on the company website"},
        {"company":"lead co","source_url":null,"website":null,"reason":"page does not exist"},
        {"company":"Script Co","source_url":"javascript:alert(1)","website":"<b>","reason":"no email address or website"},
        {"company":"Fixture Supplier","source_url":null,"website":null,"reason":"page does not exist"},
        {"company":" ","reason":"x"}, {"company":"No reason"}]') = 3;
    ASSERT (SELECT source_url IS NULL AND website IS NULL FROM aviation.panel_supplier_leads(deal) l WHERE l.company = 'Script Co'), 'only web links';
    ASSERT (SELECT count(*) FROM aviation.panel_supplier_leads(deal)) = 2, 'a supplier on the deal is no lead';
    ASSERT aviation.record_supplier_leads(search, '[{"company":"Lead Co","website":"lead.test","reason":"page does not exist"}]') = 1;
    ASSERT (SELECT l.reason = 'page does not exist' FROM aviation.panel_supplier_leads(deal) l WHERE lower(l.company) = 'lead co'), 'one row per company';
    INSERT INTO contacts (company, email, type) VALUES ('Lead Company Ltd', 'sales@lead.test', 'supplier');
    INSERT INTO rfqs (deal_id, supplier_id) SELECT deal, id FROM contacts WHERE email = 'sales@lead.test';
    ASSERT NOT EXISTS (SELECT FROM aviation.panel_supplier_leads(deal) l WHERE lower(l.company) = 'lead co'), 'added since';
    UPDATE supplier_searches SET status = 'done' WHERE id = search;
    ASSERT aviation.record_supplier_leads(search, '[{"company":"Late","reason":"x"}]') = 0, 'a finished search adds nothing';
    ASSERT aviation.record_supplier_leads(search, NULL) = 0 AND aviation.record_supplier_leads(search, '{}') = 0;
END
$$;

ROLLBACK;
\echo 'Supplier leads verified.'
