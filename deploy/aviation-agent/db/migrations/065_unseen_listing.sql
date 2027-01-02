-- The finder also keeps a supplier whose listing page refused us, when the company's own website shows the email
-- (finder/check_page.js). The record must say the listing was not seen. The default keeps the old four-argument call working.
DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['page_url text)', 'page_url text, listing_seen boolean DEFAULT true)'],
        ['''source_url'', page_url)', '''source_url'', page_url, ''listing_seen'', listing_seen)'],
        ['''reason'', ''page shows the part and the email'')', '''reason'', CASE WHEN listing_seen THEN ''page shows the part and the email''
                    ELSE ''listing page refused us; the email is on the company website'' END)']
    ];
    def text := pg_get_functiondef('aviation.record_supplier_suggestion(bigint,text,text,text)'::regprocedure);
    i integer;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        IF array_length(string_to_array(def, edits[i][1]), 1) <> 2 THEN
            RAISE EXCEPTION '065: record_supplier_suggestion does not contain % exactly once', edits[i][1];
        END IF;
        def := replace(def, edits[i][1], edits[i][2]);
    END LOOP;
    DROP FUNCTION aviation.record_supplier_suggestion(bigint, text, text, text);
    EXECUTE def;
    REVOKE ALL ON FUNCTION aviation.record_supplier_suggestion(bigint, text, text, text, boolean) FROM PUBLIC;
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_intake') THEN
        GRANT EXECUTE ON FUNCTION aviation.record_supplier_suggestion(bigint, text, text, text, boolean) TO aviation_intake;
    END IF;
END
$migration$;
