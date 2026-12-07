BEGIN;

CREATE ROLE aviation_sourcing NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION;

-- Put temporary objects last so callers cannot shadow application tables.
ALTER FUNCTION aviation.rank_suppliers(bigint, integer, text)
    SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp;
ALTER FUNCTION aviation.prepare_supplier_rfqs(bigint, integer, text)
    SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp;
ALTER FUNCTION aviation.record_supplier_draft(bigint, text)
    SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp;
ALTER FUNCTION aviation.record_supplier_reply(bigint, text, text, text)
    SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp;
ALTER FUNCTION aviation.due_supplier_follow_ups(integer, integer, timestamptz)
    SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp;

GRANT USAGE ON SCHEMA aviation TO aviation_sourcing;
GRANT EXECUTE ON FUNCTION
    aviation.rank_suppliers(bigint, integer, text),
    aviation.prepare_supplier_rfqs(bigint, integer, text),
    aviation.record_supplier_draft(bigint, text),
    aviation.record_supplier_reply(bigint, text, text, text),
    aviation.due_supplier_follow_ups(integer, integer, timestamptz)
TO aviation_sourcing;

DO $$
BEGIN
    IF to_regprocedure('aviation.prepare_supplier_rfqs(bigint,integer,text,bigint[])') IS NOT NULL THEN
        GRANT EXECUTE ON FUNCTION aviation.prepare_supplier_rfqs(bigint, integer, text, bigint[]) TO aviation_sourcing;
    END IF;
END
$$;

COMMIT;
