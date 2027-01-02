-- Deal 931 (2 January 2027; also deal 16, 30 December): a supplier reply was flagged for the operator with no reason, because
-- the reader found no price, refusal or request in it and left the note empty. The note then gives the supplier's own first
-- words (opening, from the reader), so the timeline, report and news email show what the reply says.
DO $migration$
DECLARE
    fn constant regprocedure := 'aviation.record_supplier_reply_reading(text,text,text,jsonb,text)';
    old constant text := 'result := ''needs_review'';  -- a question, an acknowledgement, or a price without its number';
    def text := pg_get_functiondef(fn);
BEGIN
    IF array_length(string_to_array(def, old), 1) <> 2 THEN
        RAISE EXCEPTION '087: % does not contain % exactly once', fn, old;
    END IF;
    EXECUTE replace(def, old, old || '
        remark := coalesce(remark, ''the supplier wrote: "'' || nullif(btrim(reply->>''opening''), '''') || ''"'');');
END
$migration$;
