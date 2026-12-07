BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

INSERT INTO contacts (company, email, type) VALUES
    ('Fixture Buyer', 'buyer@example.test', 'buyer'),
    ('Fixture Supplier', 'supplier@example.test', 'supplier')
ON CONFLICT (email, type) DO NOTHING;
INSERT INTO parts (part_number, description, aliases)
VALUES ('FIXTURE001', 'Synthetic training part', ARRAY['FIXTURE-001'])
ON CONFLICT (part_number) DO NOTHING;
INSERT INTO deals (buyer_id, part_id, qty, source, source_request_id, gmail_thread_id)
SELECT contacts.id, parts.id, 2, 'fixture', 'request-001', 'fixture-thread-001'
FROM contacts CROSS JOIN parts
WHERE contacts.email = 'buyer@example.test' AND contacts.type = 'buyer'
  AND parts.part_number = 'FIXTURE001'
ON CONFLICT (source, source_request_id, part_id) DO NOTHING;
INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed)
SELECT 'fixture-message-001', gmail_thread_id, 'buy_request', id, true
FROM deals WHERE source = 'fixture' AND source_request_id = 'request-001'
ON CONFLICT (gmail_id) DO NOTHING;
INSERT INTO rfqs (deal_id, supplier_id)
SELECT deals.id, contacts.id FROM deals CROSS JOIN contacts
WHERE deals.source = 'fixture' AND deals.source_request_id = 'request-001'
  AND contacts.email = 'supplier@example.test' AND contacts.type = 'supplier'
ON CONFLICT (deal_id, supplier_id) DO NOTHING;
COMMIT;
