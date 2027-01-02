-- Deal 16 (21 December 2026): "we found you an OH unit, it's priced at $28.5k" was saved as OH at USD 12,100. The price could
-- not be read, so the mail counted as a clarification and gave the earlier AR offer another condition at its old price.
-- A reply whose price could not be read (price_unread, from the reader) now changes no offer and goes to the operator.
DO $migration$
DECLARE
    fn constant regprocedure := 'aviation.record_supplier_reply_reading(text,text,text,jsonb,text)';
    edits constant text[][] := ARRAY[
        ['    IF target_rfq IS NOT NULL AND reply->>''outcome'' IS DISTINCT FROM ''declined''',
         '    IF reply->>''price_unread'' IS NOT NULL THEN
        remark := left(concat_ws('' · '', ''price not recorded, the supplier wrote "'' || (reply->>''price_unread'') || ''"'', remark), 300);
    END IF;
    IF target_rfq IS NOT NULL AND reply->>''price_unread'' IS NULL AND reply->>''outcome'' IS DISTINCT FROM ''declined''']
    ];
    i integer;
    def text := pg_get_functiondef(fn);
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        IF array_length(string_to_array(def, edits[i][1]), 1) <> 2 THEN
            RAISE EXCEPTION '078: % does not contain % exactly once', fn, edits[i][1];
        END IF;
        def := replace(def, edits[i][1], edits[i][2]);
    END LOOP;
    EXECUTE def;
END
$migration$;
