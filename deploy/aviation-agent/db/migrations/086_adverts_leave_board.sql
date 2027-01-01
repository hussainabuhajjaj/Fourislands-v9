-- Deals 16 and 28 (1 January 2027): 084 kept any reply with a note, so two adverts (RFQ 20, RFQ 52) stayed on the board as
-- open questions. Only a reply in which the reader found a question to us stays now; an advert leaves after 3 days again.
DO $migration$
DECLARE
    fn constant regprocedure := 'aviation.panel_agent_board()';
    old constant text := 'v.note IS NOT NULL';
    def text := pg_get_functiondef(fn);
BEGIN
    IF array_length(string_to_array(def, old), 1) <> 2 THEN
        RAISE EXCEPTION '086: % does not contain % exactly once', fn, old;
    END IF;
    EXECUTE replace(def, old, 'v.asks <> ''{}''');
END
$migration$;
