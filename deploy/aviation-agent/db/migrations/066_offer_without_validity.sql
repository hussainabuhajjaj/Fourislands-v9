-- An offer whose supplier stated no validity date can be priced (decided 20 December 2026): before, it was skipped
-- forever (deal 16, offer 5). An expired offer still cannot. The operator still approves every buyer quote, and the
-- supplier follow-up already asks how long the quote is valid.
DO $migration$
DECLARE
    old constant text := 'AND sq.valid_until > now()';
    def text := pg_get_functiondef('aviation.quote_margin_input(bigint,bigint,text,integer,bigint)'::regprocedure);
BEGIN
    IF array_length(string_to_array(def, old), 1) <> 2 THEN
        RAISE EXCEPTION '066: quote_margin_input does not contain the validity check exactly once';
    END IF;
    EXECUTE replace(def, old, 'AND (sq.valid_until IS NULL OR sq.valid_until > now())');
END
$migration$;
