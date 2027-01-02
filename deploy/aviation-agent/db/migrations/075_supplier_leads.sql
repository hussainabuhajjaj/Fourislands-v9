-- 24 of 37 companies the web search suggested since 16 December 2026 were dropped for want of a proven email, and the
-- operator only saw a count. They are listed on the deal now, so the operator can follow them up.
CREATE TABLE aviation.supplier_leads (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    deal_id bigint NOT NULL REFERENCES aviation.deals(id) ON DELETE CASCADE,
    search_id bigint NOT NULL REFERENCES aviation.supplier_searches(id) ON DELETE CASCADE,
    company text NOT NULL CHECK (length(company) BETWEEN 1 AND 160),
    source_url text CHECK (source_url ~* '^https?://[^[:space:]]+$' AND length(source_url) <= 500),
    website text CHECK (website ~ '^[a-z0-9.-]+$' AND length(website) <= 253),
    reason text NOT NULL CHECK (length(reason) <= 160),
    found_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX supplier_leads_company ON aviation.supplier_leads (deal_id, lower(company));

-- The names, links and reasons come from a web search: anything malformed is left out. Runs before the search is finished.
CREATE FUNCTION aviation.record_supplier_leads(target_search bigint, leads jsonb)
RETURNS bigint
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH listed AS (
        SELECT DISTINCT ON (lower(btrim(x.company))) s.deal_id, s.id AS search_id, btrim(x.company) AS company,
            CASE WHEN x.source_url ~* '^https?://[^[:space:]]+$' AND length(x.source_url) <= 500 THEN x.source_url END AS source_url,
            CASE WHEN x.website ~ '^[a-z0-9.-]+$' AND length(x.website) <= 253 THEN x.website END AS website,
            left(x.reason, 160) AS reason
        FROM supplier_searches s
        CROSS JOIN jsonb_to_recordset(CASE WHEN jsonb_typeof(leads) = 'array' THEN leads ELSE '[]' END)
            AS x(company text, source_url text, website text, reason text)
        WHERE s.id = target_search AND s.status = 'claimed' AND x.reason IS NOT NULL AND length(btrim(x.company)) BETWEEN 1 AND 160
        ORDER BY lower(btrim(x.company)) LIMIT 10
    ), saved AS (
        INSERT INTO supplier_leads (deal_id, search_id, company, source_url, website, reason) SELECT * FROM listed
        ON CONFLICT (deal_id, lower(company)) DO UPDATE SET search_id = EXCLUDED.search_id, source_url = coalesce(EXCLUDED.source_url, supplier_leads.source_url),
            website = coalesce(EXCLUDED.website, supplier_leads.website), reason = EXCLUDED.reason, found_at = now()
        RETURNING 1)
    SELECT count(*) FROM saved;
$$;

CREATE FUNCTION aviation.panel_supplier_leads(target_deal bigint)
RETURNS TABLE (company text, source_url text, website text, reason text, found_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    -- A company that was added since is no lead any more.
    SELECT l.company, l.source_url, l.website, l.reason, l.found_at FROM supplier_leads l
    WHERE l.deal_id = target_deal AND NOT aviation.company_on_deal(target_deal, l.company, 'lead@' || coalesce(l.website, 'none.invalid'))
    ORDER BY l.found_at DESC, l.id DESC LIMIT 30;
$$;

REVOKE ALL ON aviation.supplier_leads FROM PUBLIC;
REVOKE ALL ON FUNCTION aviation.record_supplier_leads(bigint, jsonb), aviation.panel_supplier_leads(bigint) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_intake') THEN
        GRANT EXECUTE ON FUNCTION aviation.record_supplier_leads(bigint, jsonb) TO aviation_intake;
    END IF;
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_supplier_leads(bigint) TO aviation_quote;
    END IF;
END
$$;
