-- The agent approves the suppliers it finds (decided 13 December 2026). A supplier is only recorded after the page
-- check (finder/check_page.js): the page shows the exact part number and the email is on the page or the company's
-- own domain. On a deal the operator already reviewed (sourcing or later) the RFQ is created at once and drafted and
-- sent like any approved supplier; on a deal still waiting for review the listing waits for the operator as before.
DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['    listing bigint;
BEGIN', '    listing bigint;
    new_rfq bigint;
BEGIN'],
        ['    RETURN listing;
END', '    IF target.status IN (''sourcing'', ''rfq_sent'', ''quotes_received'') THEN
        INSERT INTO rfqs (deal_id, supplier_id) VALUES (target.id, supplier)
        ON CONFLICT (deal_id, supplier_id) DO NOTHING RETURNING id INTO new_rfq;
        IF new_rfq IS NOT NULL THEN
            INSERT INTO audit_log (deal_id, actor, action, input, output)
            VALUES (target.id, ''agent:supplier_finder'', ''supplier_listing_approved'',
                jsonb_build_object(''listing_id'', listing, ''reason'', ''page shows the part and the email''),
                jsonb_build_object(''rfq_id'', new_rfq));
        END IF;
    END IF;
    RETURN listing;
END']
    ];
    def text := pg_get_functiondef('aviation.record_supplier_suggestion(bigint,text,text,text)'::regprocedure);
    i integer;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        IF array_length(string_to_array(def, edits[i][1]), 1) <> 2 THEN
            RAISE EXCEPTION '052: record_supplier_suggestion does not contain % exactly once', edits[i][1];
        END IF;
        def := replace(def, edits[i][1], edits[i][2]);
    END LOOP;
    EXECUTE def;
END
$migration$;
