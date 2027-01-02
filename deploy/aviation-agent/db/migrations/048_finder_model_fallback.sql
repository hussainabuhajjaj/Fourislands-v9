-- Supplier searches start on the small model; one that ends with no supplier found (none returned, all dropped by
-- the page check, or an error) is queued once more for the large model (decided 9 December 2026).
ALTER TABLE aviation.supplier_searches
    ADD COLUMN model text NOT NULL DEFAULT 'small' CHECK (model IN ('small', 'large'));

-- Each function keeps its live body with only these changes; every edit must match exactly once.
DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.claim_supplier_searches(integer,integer)', 'known_emails text[])', 'known_emails text[], model text)'],
        ['aviation.claim_supplier_searches(integer,integer)', 'RETURNING s.id, s.deal_id', 'RETURNING s.id, s.deal_id, s.model'],
        ['aviation.claim_supplier_searches(integer,integer)', '
    FROM claimed c JOIN deals d', ', c.model
    FROM claimed c JOIN deals d'],
        ['aviation.finish_supplier_search(bigint,text,text)', '
    UPDATE supplier_searches SET status = CASE WHEN failure IS NULL', '
    UPDATE supplier_searches SET status = ''queued'', model = ''large'', claimed_at = NULL,
        note = left(''small model: '' || coalesce(failure, summary, ''no supplier''), 300)
    WHERE id = target_search AND status = ''claimed'' AND model = ''small'' AND supplier_searches.found = 0 RETURNING * INTO search;
    IF FOUND THEN RETURN ''retry''; END IF;
    UPDATE supplier_searches SET status = CASE WHEN failure IS NULL']
    ];
    i integer;
    fn regprocedure;
    def text;
BEGIN
    -- Edits of one function are applied together; claim_supplier_searches changes its result columns, so it is dropped first.
    FOR i IN 1 .. array_length(edits, 1) LOOP
        IF fn IS DISTINCT FROM edits[i][1]::regprocedure THEN
            fn := edits[i][1]::regprocedure;
            def := pg_get_functiondef(fn);
        END IF;
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '048: % does not contain % exactly once', fn, edits[i][2];
        END IF;
        def := replace(def, edits[i][2], edits[i][3]);
        IF i = array_length(edits, 1) OR edits[i + 1][1]::regprocedure <> fn THEN
            IF fn = 'aviation.claim_supplier_searches(integer,integer)'::regprocedure THEN
                EXECUTE 'DROP FUNCTION aviation.claim_supplier_searches(integer, integer)';
            END IF;
            EXECUTE def;
        END IF;
    END LOOP;
END
$migration$;

REVOKE ALL ON FUNCTION aviation.claim_supplier_searches(integer, integer) FROM PUBLIC;
DO $$
BEGIN
    -- The n8n agents log in as aviation_intake (see 031).
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_intake') THEN
        GRANT EXECUTE ON FUNCTION aviation.claim_supplier_searches(integer, integer) TO aviation_intake;
    END IF;
END
$$;
