-- The operator can add, edit, remove and approve suppliers after the first RFQs went out (decided 7 December 2026).
-- The deal keeps its status (rfq_sent or quotes_received), so supplier replies keep being read; earlier, adding a
-- supplier reopened sourcing and paused the reply reader until the new RFQ was sent.
-- Each function keeps its current body (latest migration) with only the status check widened, so the edit is
-- applied to the live definition; every replacement must match exactly once or the migration fails.
DO $migration$
DECLARE
    open_states constant text := '''new'',''needs_review'',''sourcing'',''rfq_sent'',''quotes_received''';
    edits constant text[][] := ARRAY[
        ['aviation.record_deal_supplier_listing(bigint,text,text,text,text,integer)',
         'd.status IN (''new'',''needs_review'',''sourcing'')', 'd.status IN (' || open_states || ')'],
        ['aviation.edit_panel_supplier_listing(bigint,bigint,text,text,text,text,integer,text)',
         'status IN (''new'',''needs_review'',''sourcing'')', 'status IN (' || open_states || ')'],
        ['aviation.remove_panel_sourcing_record(bigint,bigint,text,text)',
         'status IN (''new'',''needs_review'',''sourcing'')', 'status IN (' || open_states || ')'],
        ['aviation.approve_deal_supplier_listing(bigint,bigint,text)',
         'IF state NOT IN (''new'',''needs_review'',''sourcing'')', 'IF state NOT IN (' || open_states || ')'],
        ['aviation.approve_deal_supplier_listing(bigint,bigint,text)',
         'status=''sourcing'' WHERE id=target_deal AND status<>''sourcing''',
         'status=''sourcing'' WHERE id=target_deal AND status IN (''new'',''needs_review'')'],
        ['aviation.approved_rfqs_awaiting_draft(integer)',
         'd.status = ''sourcing''', 'd.status IN (''sourcing'', ''rfq_sent'', ''quotes_received'')'],
        ['aviation.prepare_supplier_rfqs(bigint,integer,text,bigint[])',
         'd.status = ''sourcing''', 'd.status IN (''sourcing'', ''rfq_sent'', ''quotes_received'')'],
        ['aviation.record_supplier_suggestion(bigint,text,text,text)',
         'IF target.status = ''rfq_sent'' THEN UPDATE deals SET status = ''sourcing'' WHERE id = target.id; END IF;', '']
    ];
    i integer;
    fn regprocedure;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        fn := edits[i][1]::regprocedure;
        def := pg_get_functiondef(fn);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '041: % does not contain % exactly once', fn, edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;
