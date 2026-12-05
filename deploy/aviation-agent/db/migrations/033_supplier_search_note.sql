-- A finished supplier search keeps the agent's summary (what the web returned, what was skipped and why each
-- candidate was dropped), so an empty result can be told apart from a too-strict check (4 December 2026).
DROP FUNCTION aviation.finish_supplier_search(bigint, text);

CREATE FUNCTION aviation.finish_supplier_search(target_search bigint, failure text, summary text DEFAULT NULL)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE search supplier_searches%ROWTYPE;
BEGIN
    UPDATE supplier_searches SET status = CASE WHEN failure IS NULL THEN 'done' ELSE 'failed' END,
        note = left(coalesce(failure, summary), 300), finished_at = now()
    WHERE id = target_search AND status = 'claimed' RETURNING * INTO search;
    IF NOT FOUND THEN RETURN NULL; END IF;
    -- No supplier found (or the search failed) leaves the deal waiting on the operator.
    INSERT INTO audit_log (deal_id, actor, action, output)
    VALUES (search.deal_id, 'agent:supplier_finder',
        CASE WHEN search.status = 'done' AND search.found > 0 THEN 'supplier_search_done' ELSE 'supplier_search_needs_review' END,
        jsonb_build_object('search_id', search.id, 'found', search.found, 'note', search.note));
    RETURN search.status;
END
$$;

REVOKE ALL ON FUNCTION aviation.finish_supplier_search(bigint, text, text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_intake') THEN
        GRANT EXECUTE ON FUNCTION aviation.finish_supplier_search(bigint, text, text) TO aviation_intake;
    END IF;
END
$$;
