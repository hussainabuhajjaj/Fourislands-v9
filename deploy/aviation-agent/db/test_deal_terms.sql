BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    fixture deals%ROWTYPE;
    part text;
    supplier bigint;
    draft record;
    alternate bigint;
    exotic bigint;
BEGIN
    SELECT * INTO STRICT fixture FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001';
    SELECT p.part_number INTO STRICT part FROM parts p WHERE p.id = fixture.part_id;
    UPDATE deals SET condition = 'NE', status = 'sourcing', aog = false, alternate_conditions = '{}' WHERE id = fixture.id;
    UPDATE rfqs SET draft_claimed_at = now() WHERE deal_id = fixture.id;

    -- Only an admin sets terms; alternates are kept in a fixed order without duplicates or the wanted condition.
    ASSERT aviation.set_panel_deal_terms(fixture.id, ARRAY['SV', 'NE', 'NS', 'SV'], true, 'agent:x') IS NULL;
    ASSERT aviation.set_panel_deal_terms(fixture.id, ARRAY['XX'], true, 'admin:1') IS NULL;
    ASSERT aviation.set_panel_deal_terms(fixture.id, ARRAY['SV', 'NE', 'NS', 'SV'], true, 'admin:1') = fixture.id;
    ASSERT (SELECT t.alternate_conditions = '{NS,SV}' AND t.aog FROM aviation.panel_deal_terms(fixture.id) t);
    ASSERT EXISTS (SELECT FROM audit_log WHERE deal_id = fixture.id AND action = 'deal_terms_changed' AND actor = 'admin:1');

    -- A seller listing an accepted alternate condition can be approved; another condition cannot.
    alternate := aviation.record_deal_supplier_listing(fixture.id, 'Alt Supplier', 'alt@terms.test', part, 'SV', 2);
    exotic := aviation.record_deal_supplier_listing(fixture.id, 'As Removed', 'ar@terms.test', part, 'AR', 2);
    ASSERT (SELECT l.condition_matches FROM aviation.panel_supplier_listings(fixture.id) l WHERE l.id = alternate);
    ASSERT NOT (SELECT l.condition_matches FROM aviation.panel_supplier_listings(fixture.id) l WHERE l.id = exotic);
    ASSERT aviation.approve_deal_supplier_listing(fixture.id, alternate, 'admin:1') IS NOT NULL;
    ASSERT aviation.approve_deal_supplier_listing(fixture.id, exotic, 'admin:1') IS NULL;
    SELECT id INTO STRICT supplier FROM contacts WHERE email = 'alt@terms.test' AND type = 'supplier';

    -- The approved supplier waits for its draft only while agents may draft.
    ASSERT aviation.set_agent_control('paused', NULL, 'admin:1') = 'paused';
    ASSERT NOT EXISTS (SELECT FROM aviation.approved_rfqs_awaiting_draft(5));
    ASSERT aviation.set_agent_control('draft', NULL, 'admin:1') = 'draft';
    ASSERT (SELECT a.approved_supplier_ids = ARRAY[supplier] FROM aviation.approved_rfqs_awaiting_draft(5) a WHERE a.deal_id = fixture.id);

    -- The draft carries AOG and the alternates; once claimed it is not offered again.
    SELECT * INTO STRICT draft FROM aviation.prepare_supplier_rfqs(fixture.id, 5, 'USD', ARRAY[supplier]);
    ASSERT draft.message LIKE 'URGENT - AOG requirement.%', draft.message;
    ASSERT draft.message LIKE '%Condition: NE (also acceptable: NS, SV)%', draft.message;
    ASSERT NOT EXISTS (SELECT FROM aviation.approved_rfqs_awaiting_draft(5) a WHERE a.deal_id = fixture.id);

    -- Without terms the text is unchanged from 014.
    ASSERT aviation.set_panel_deal_terms(fixture.id, '{}', false, 'admin:1') = fixture.id;
    UPDATE rfqs SET draft_claimed_at = NULL WHERE deal_id = fixture.id AND supplier_id = supplier;
    SELECT * INTO STRICT draft FROM aviation.prepare_supplier_rfqs(fixture.id, 5, 'USD', ARRAY[supplier]);
    ASSERT draft.message LIKE 'Please quote price and availability%' AND draft.message LIKE '%Condition: NE' || E'\n' || '%', draft.message;

    -- The mailbox signature closes the draft once one is set (035).
    ASSERT draft.message LIKE '%quote validity.', draft.message;
    PERFORM aviation.set_agent_mailbox('sales@terms.test', 'Four Islands Sales', 'Regards,' || chr(10) || 'Four Islands Sales', 'admin:1');
    UPDATE rfqs SET draft_claimed_at = NULL WHERE deal_id = fixture.id AND supplier_id = supplier;
    SELECT * INTO STRICT draft FROM aviation.prepare_supplier_rfqs(fixture.id, 5, 'USD', ARRAY[supplier]);
    ASSERT draft.message LIKE '%quote validity.' || E'\n\n' || 'Regards,' || E'\n' || 'Four Islands Sales', draft.message;
END
$$;
ROLLBACK;
\echo 'Deal terms and RFQ auto-start verified.'
