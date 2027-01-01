-- Deal 16 (1 January 2027): since 084 open questions have no end date, and the board named the oldest one, so Privé Aero's
-- reply of 14 December hid AvioDirect's offer of 31 December. The newest open reply is named first.
DO $migration$
DECLARE
    fn constant regprocedure := 'aviation.panel_agent_board()';
    old constant text := 'ORDER BY v.reviewed_at LIMIT 1';
    def text := pg_get_functiondef(fn);
BEGIN
    IF array_length(string_to_array(def, old), 1) <> 2 THEN
        RAISE EXCEPTION '085: % does not contain % exactly once', fn, old;
    END IF;
    EXECUTE replace(def, old, 'ORDER BY v.reviewed_at DESC LIMIT 1');
END
$migration$;
