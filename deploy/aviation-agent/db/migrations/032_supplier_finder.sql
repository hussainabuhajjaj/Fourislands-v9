-- Supplier finder: when every RFQ on a deal is declined or unanswered, or the operator asks, an agent searches
-- outside the marketplace and adds suppliers to the shortlist as unconfirmed suggestions (decided 3 December 2026).
-- The agent never states stock: a suggestion has no quantity until the supplier answers, and the operator still
-- approves each supplier before an RFQ exists.

-- Adding suppliers to a deal that already sent RFQs reopens sourcing; the next sent RFQ moves it back to rfq_sent.
CREATE OR REPLACE FUNCTION aviation.deal_transition_allowed(previous aviation.deal_status, next aviation.deal_status)
RETURNS boolean LANGUAGE sql IMMUTABLE STRICT
SET search_path = pg_catalog, aviation
AS $$
    SELECT CASE previous
        WHEN 'new' THEN next IN ('needs_review', 'sourcing', 'lost', 'cancelled')
        WHEN 'needs_review' THEN next IN ('sourcing', 'lost', 'cancelled')
        WHEN 'sourcing' THEN next IN ('needs_review', 'rfq_sent', 'lost', 'cancelled')
        WHEN 'rfq_sent' THEN next IN ('needs_review', 'sourcing', 'quotes_received', 'lost', 'cancelled')
        WHEN 'quotes_received' THEN next IN ('needs_review', 'quoted', 'lost', 'cancelled')
        WHEN 'quoted' THEN next IN ('needs_review', 'po_received', 'lost', 'cancelled')
        WHEN 'po_received' THEN next IN ('shipping', 'cancelled')
        WHEN 'shipping' THEN next IN ('delivered', 'cancelled')
        ELSE false
    END
$$;

ALTER TABLE aviation.deal_supplier_listings
    ALTER COLUMN quantity DROP NOT NULL,
    ADD COLUMN found_by text CHECK (found_by = 'agent:supplier_finder'),
    ADD COLUMN source_url text CHECK (source_url ~ '^https://[^[:space:]]+$' AND length(source_url) <= 500),
    ADD CONSTRAINT listing_quantity_or_suggestion CHECK (quantity IS NOT NULL OR found_by IS NOT NULL);

-- A suggestion with no stated quantity may be approved: the RFQ asks the supplier for availability.
DROP FUNCTION aviation.panel_supplier_listings(bigint);
CREATE FUNCTION aviation.panel_supplier_listings(target_deal bigint)
RETURNS TABLE (id bigint, company text, email text, part_number text, condition text, quantity integer,
    part_matches boolean, condition_matches boolean, quantity_covers boolean, rfq_id bigint,
    found_by text, source_url text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT l.id,c.company,c.email,l.part_number,l.condition,l.quantity,
        l.part_number=p.part_number, coalesce(l.condition=upper(d.condition),false),
        coalesce(l.quantity>=d.qty, l.found_by IS NOT NULL), r.id, l.found_by, l.source_url
    FROM deal_supplier_listings l JOIN contacts c ON c.id=l.supplier_id
    JOIN deals d ON d.id=l.deal_id JOIN parts p ON p.id=d.part_id
    LEFT JOIN rfqs r ON r.deal_id=l.deal_id AND r.supplier_id=l.supplier_id
        AND l.part_number=p.part_number AND l.condition=upper(d.condition)
    WHERE l.deal_id=target_deal ORDER BY l.id;
$$;

CREATE TABLE aviation.supplier_searches (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    deal_id bigint NOT NULL REFERENCES aviation.deals,
    requested_by text NOT NULL CHECK (requested_by ~ '^(admin:[1-9][0-9]*|agent:supplier_finder)$'),
    status text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'claimed', 'done', 'failed')),
    found integer NOT NULL DEFAULT 0 CHECK (found >= 0),
    note text CHECK (length(note) <= 300),
    created_at timestamptz NOT NULL DEFAULT now(),
    claimed_at timestamptz,
    finished_at timestamptz
);
CREATE UNIQUE INDEX supplier_searches_open_idx ON aviation.supplier_searches (deal_id) WHERE status IN ('queued', 'claimed');

-- Marks a sent RFQ as declined from the panel when the supplier says it has no stock or will not quote.
CREATE FUNCTION aviation.record_panel_rfq_decline(target_deal bigint, target_rfq bigint, reply_outcome text, reviewer text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE declined bigint;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$' OR reply_outcome NOT IN ('no_bid', 'out_of_stock') THEN
        RETURN NULL;
    END IF;
    UPDATE rfqs SET status = reply_outcome
    WHERE id = target_rfq AND deal_id = target_deal AND status = 'sent' AND sent_at IS NOT NULL
      AND NOT EXISTS (SELECT FROM supplier_quotes q WHERE q.rfq_id = target_rfq)
    RETURNING id INTO declined;
    IF declined IS NOT NULL THEN
        INSERT INTO audit_log (deal_id, actor, action, input, output)
        VALUES (target_deal, reviewer, 'supplier_reply', jsonb_build_object('source', 'panel'),
            jsonb_build_object('rfq_id', declined, 'outcome', reply_outcome));
    END IF;
    RETURN declined;
END
$$;

CREATE FUNCTION aviation.request_supplier_search(target_deal bigint, reviewer text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE search bigint;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$' THEN RETURN NULL; END IF;
    PERFORM 1 FROM deals WHERE id = target_deal AND status IN ('needs_review', 'sourcing', 'rfq_sent')
        AND condition IN ('NE', 'NS', 'OH', 'SV', 'AR') FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT id INTO search FROM supplier_searches WHERE deal_id = target_deal AND status IN ('queued', 'claimed');
    IF FOUND THEN RETURN search; END IF;
    INSERT INTO supplier_searches (deal_id, requested_by) VALUES (target_deal, reviewer) RETURNING id INTO search;
    INSERT INTO audit_log (deal_id, actor, action, output)
    VALUES (target_deal, reviewer, 'supplier_search_requested', jsonb_build_object('search_id', search));
    RETURN search;
END
$$;

-- Queues one automatic search for deals whose every sent RFQ was declined or went unanswered for quiet_days,
-- then claims queued searches (and searches stuck for an hour). Runs only in draft or send mode.
CREATE FUNCTION aviation.claim_supplier_searches(batch integer, quiet_days integer)
RETURNS TABLE (search_id bigint, deal_id bigint, part_number text, condition text, quantity integer,
    certificates text[], known_emails text[])
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
#variable_conflict use_column
BEGIN
    IF (SELECT c.mode FROM aviation.agent_control() c) NOT IN ('draft', 'send') THEN RETURN; END IF;

    INSERT INTO supplier_searches (deal_id, requested_by)
    SELECT d.id, 'agent:supplier_finder' FROM deals d
    WHERE d.status = 'rfq_sent' AND d.condition IN ('NE', 'NS', 'OH', 'SV', 'AR')
      AND NOT EXISTS (SELECT FROM supplier_searches s WHERE s.deal_id = d.id)
      AND NOT EXISTS (SELECT FROM rfqs r JOIN supplier_quotes q ON q.rfq_id = r.id WHERE r.deal_id = d.id)
      AND EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id AND r.sent_at IS NOT NULL)
      AND NOT EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id AND r.sent_at IS NOT NULL
          AND r.status NOT IN ('no_bid', 'out_of_stock')
          AND r.sent_at > now() - make_interval(days => greatest(quiet_days, 1)))
    ON CONFLICT DO NOTHING;

    RETURN QUERY
    WITH claimed AS (
        UPDATE supplier_searches s SET status = 'claimed', claimed_at = now()
        WHERE s.id IN (SELECT x.id FROM supplier_searches x
                       WHERE x.status = 'queued' OR (x.status = 'claimed' AND x.claimed_at < now() - interval '1 hour')
                       ORDER BY x.id LIMIT least(greatest(batch, 1), 5) FOR UPDATE SKIP LOCKED)
        RETURNING s.id, s.deal_id
    )
    SELECT c.id, d.id, coalesce(p.aliases[1], p.part_number), d.condition, d.qty, d.certs_required,
        ARRAY(SELECT k.email FROM contacts k WHERE k.id = d.buyer_id
              UNION SELECT k.email FROM deal_supplier_listings l JOIN contacts k ON k.id = l.supplier_id WHERE l.deal_id = d.id
              UNION SELECT k.email FROM rfqs r JOIN contacts k ON k.id = r.supplier_id WHERE r.deal_id = d.id)
    FROM claimed c JOIN deals d ON d.id = c.deal_id JOIN parts p ON p.id = d.part_id;
END
$$;

-- One supplier the agent found: the page at source_url names the part, and the email is the supplier's own.
CREATE FUNCTION aviation.record_supplier_suggestion(target_search bigint, company_name text, contact_email text, page_url text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    search supplier_searches%ROWTYPE;
    target deals%ROWTYPE;
    buyer_email text;
    supplier bigint;
    listing bigint;
BEGIN
    contact_email := lower(btrim(contact_email));
    company_name := btrim(company_name);
    SELECT * INTO search FROM supplier_searches WHERE id = target_search AND status = 'claimed' FOR UPDATE;
    IF NOT FOUND OR contact_email IS NULL OR company_name IS NULL OR page_url IS NULL OR contact_email !~ '^[^[:space:]@<>]+@[^[:space:]@<>]+[.][^[:space:]@<>]+$' OR length(contact_email) > 254
        OR length(company_name) NOT BETWEEN 1 AND 160 OR page_url !~ '^https://[^[:space:]]+$' OR length(page_url) > 500 THEN
        RETURN NULL;
    END IF;
    SELECT * INTO target FROM deals WHERE id = search.deal_id AND status IN ('needs_review', 'sourcing', 'rfq_sent') FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT email INTO buyer_email FROM contacts WHERE id = target.buyer_id;
    IF contact_email = buyer_email OR EXISTS (SELECT FROM deal_supplier_listings l JOIN contacts c ON c.id = l.supplier_id
            WHERE l.deal_id = target.id AND c.email = contact_email)
        OR EXISTS (SELECT FROM rfqs r JOIN contacts c ON c.id = r.supplier_id WHERE r.deal_id = target.id AND c.email = contact_email) THEN
        RETURN NULL;
    END IF;

    IF target.status = 'rfq_sent' THEN UPDATE deals SET status = 'sourcing' WHERE id = target.id; END IF;
    INSERT INTO contacts (company, email, type) VALUES (company_name, contact_email, 'supplier') ON CONFLICT (email, type) DO NOTHING;
    SELECT id INTO STRICT supplier FROM contacts WHERE email = contact_email AND type = 'supplier';
    INSERT INTO deal_supplier_listings (deal_id, supplier_id, part_number, condition, quantity, found_by, source_url)
    SELECT target.id, supplier, p.part_number, target.condition, NULL, 'agent:supplier_finder', page_url
    FROM parts p WHERE p.id = target.part_id
    RETURNING id INTO listing;
    UPDATE supplier_searches s SET found = s.found + 1 WHERE s.id = target_search;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (target.id, 'agent:supplier_finder', 'supplier_suggested',
        jsonb_build_object('search_id', target_search, 'source_url', page_url),
        jsonb_build_object('listing_id', listing, 'company', company_name));
    RETURN listing;
END
$$;

CREATE FUNCTION aviation.finish_supplier_search(target_search bigint, failure text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE search supplier_searches%ROWTYPE;
BEGIN
    UPDATE supplier_searches SET status = CASE WHEN failure IS NULL THEN 'done' ELSE 'failed' END,
        note = left(failure, 300), finished_at = now()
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

CREATE FUNCTION aviation.panel_supplier_search(target_deal bigint)
RETURNS TABLE (id bigint, requested_by text, status text, found integer, note text, created_at timestamptz, finished_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT s.id, s.requested_by, s.status, s.found, s.note, s.created_at, s.finished_at
    FROM supplier_searches s WHERE s.deal_id = target_deal ORDER BY s.id DESC LIMIT 1;
$$;

REVOKE ALL ON FUNCTION aviation.panel_supplier_listings(bigint), aviation.record_panel_rfq_decline(bigint, bigint, text, text),
    aviation.request_supplier_search(bigint, text), aviation.claim_supplier_searches(integer, integer),
    aviation.record_supplier_suggestion(bigint, text, text, text), aviation.finish_supplier_search(bigint, text),
    aviation.panel_supplier_search(bigint) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_supplier_listings(bigint), aviation.record_panel_rfq_decline(bigint, bigint, text, text),
            aviation.request_supplier_search(bigint, text), aviation.panel_supplier_search(bigint) TO aviation_quote;
    END IF;
    -- The n8n agents log in as aviation_intake (see 031).
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_intake') THEN
        GRANT EXECUTE ON FUNCTION aviation.claim_supplier_searches(integer, integer),
            aviation.record_supplier_suggestion(bigint, text, text, text), aviation.finish_supplier_search(bigint, text) TO aviation_intake;
    END IF;
END
$$;
