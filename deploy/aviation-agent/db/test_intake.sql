BEGIN;
DO $$
DECLARE
    request jsonb := '{"category":"buy_request","confidence":1,"language":"es","aog":true,"parts":[{"part_number":"AB - 123","quantity":2,"condition":"NE","certs_required":["CoC"]}]}';
    first jsonb;
    website_first jsonb;
BEGIN
    first := aviation.record_intake('gmail','fixture-mail-1','test-thread','buyer@example.test',request);
    ASSERT first->>'review' = 'false';
    ASSERT jsonb_array_length(first->'deal_ids') = 1;
    ASSERT first = aviation.record_intake('gmail','fixture-mail-1','test-thread','buyer@example.test',request);
    ASSERT first = aviation.record_intake('gmail','fixture-mail-2','test-thread','buyer@example.test',request);
    ASSERT (SELECT count(*) FROM aviation.deals WHERE gmail_thread_id = 'test-thread') = 1;
    ASSERT EXISTS (SELECT 1 FROM aviation.parts WHERE part_number = 'AB123' AND 'AB - 123' = ANY(aliases));
    ASSERT aviation.record_intake('gmail','fixture-mail-3','review-thread','buyer@example.test',
        jsonb_set(request,'{confidence}','0.4'))->>'review' = 'true';
    website_first := aviation.record_intake('website','fixture-form',NULL,'buyer@example.test',request);
    ASSERT website_first->>'review' = 'false';
    ASSERT jsonb_array_length(website_first->'deal_ids') = 1;
    ASSERT website_first = aviation.record_intake('website','fixture-form',NULL,'buyer@example.test',request);
END
$$;
ROLLBACK;
