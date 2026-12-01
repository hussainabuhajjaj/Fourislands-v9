CREATE TABLE aviation.intake_events (
    source text NOT NULL CHECK (source IN ('gmail', 'website')),
    event_id text NOT NULL CHECK (event_id <> ''),
    classification jsonb NOT NULL,
    result jsonb,
    PRIMARY KEY (source, event_id)
);

CREATE FUNCTION aviation.record_intake(
    origin text, event_key text, thread text, sender text, classification jsonb
) RETURNS jsonb LANGUAGE plpgsql SET search_path = pg_catalog, aviation AS $$
DECLARE
    entry record;
    buyer bigint;
    part bigint;
    deal bigint;
    linked bigint[];
    ids bigint[] := '{}';
    review boolean;
    outcome jsonb;
    category text := classification->>'category';
BEGIN
    IF origin = 'gmail' AND coalesce(thread, '') = '' THEN
        RAISE EXCEPTION 'Gmail intake requires a thread ID';
    END IF;
    INSERT INTO intake_events (source, event_id, classification)
    VALUES (origin, event_key, classification) ON CONFLICT DO NOTHING;
    SELECT result INTO outcome FROM intake_events
    WHERE source = origin AND event_id = event_key FOR UPDATE;
    IF outcome IS NOT NULL THEN
        RETURN outcome;
    END IF;

    -- Distinct messages in the same thread can arrive concurrently.
    IF thread IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtextextended(thread, 63103));
    END IF;

    review := coalesce((classification->>'confidence')::numeric < 0.85, true)
        OR coalesce(category, 'other') IN ('other', 'needs_review');
    IF category = 'buy_request' THEN
        review := review OR NOT EXISTS (SELECT 1 FROM jsonb_array_elements(classification->'parts'))
            OR coalesce(sender, '') !~ '^[^[:space:]@<>]+@[^[:space:]@<>]+[.][^[:space:]@<>]+$';
        review := review OR EXISTS (
            SELECT 1 FROM jsonb_array_elements(classification->'parts') AS item
            WHERE coalesce(upper(regexp_replace(item->>'part_number', '[[:space:]‐‑–—-]', '', 'g')), '')
                    !~ '^[A-Z0-9][A-Z0-9./_]{0,79}$'
                OR coalesce((item->>'quantity')::integer, 0) <= 0
                OR trim(coalesce(item->>'condition', '')) = ''
        );
        IF NOT review THEN
            INSERT INTO contacts (company, email, type)
            VALUES (lower(trim(sender)), lower(trim(sender)), 'buyer')
            ON CONFLICT (email, type) DO NOTHING;
            SELECT id INTO buyer FROM contacts WHERE email = lower(trim(sender)) AND type = 'buyer';
        END IF;
        FOR entry IN
            SELECT item, upper(regexp_replace(item->>'part_number', '[[:space:]‐‑–—-]', '', 'g')) AS normalized
            FROM jsonb_array_elements(classification->'parts') AS item
        LOOP
            IF buyer IS NULL THEN CONTINUE; END IF;
            INSERT INTO parts (part_number, aliases)
            VALUES (entry.normalized, ARRAY[entry.item->>'part_number'])
            ON CONFLICT (part_number) DO UPDATE
                SET aliases = CASE WHEN excluded.aliases[1] = ANY(parts.aliases)
                    THEN parts.aliases ELSE parts.aliases || excluded.aliases END
            RETURNING id INTO part;
            SELECT array_agg(id ORDER BY id) INTO linked FROM deals
            WHERE gmail_thread_id = thread AND buyer_id = buyer AND part_id = part
                AND status NOT IN ('delivered', 'lost', 'cancelled');
            IF cardinality(linked) > 1 THEN
                review := true;
                CONTINUE;
            END IF;
            deal := linked[1];
            IF deal IS NULL THEN
                INSERT INTO deals (
                    buyer_id, part_id, qty, condition, certs_required, source,
                    source_request_id, status, aog, gmail_thread_id
                ) VALUES (
                    buyer, part, (entry.item->>'quantity')::integer, entry.item->>'condition',
                    ARRAY(SELECT jsonb_array_elements_text(entry.item->'certs_required')),
                    origin, event_key, CASE WHEN review THEN 'needs_review' ELSE 'new' END::deal_status,
                    coalesce((classification->>'aog')::boolean, false), thread
                ) ON CONFLICT (source, source_request_id, part_id) DO NOTHING;
                SELECT id INTO deal FROM deals WHERE source = origin AND source_request_id = event_key AND part_id = part;
            END IF;
            IF NOT deal = ANY(ids) THEN ids := array_append(ids, deal); END IF;
        END LOOP;
    ELSIF origin = 'gmail' AND NOT review THEN
        SELECT array_agg(DISTINCT id ORDER BY id) INTO linked FROM deals
        WHERE gmail_thread_id = thread AND status NOT IN ('delivered', 'lost', 'cancelled');
        IF cardinality(linked) = 1 THEN ids := linked; ELSE review := true; END IF;
    END IF;

    IF origin = 'gmail' THEN
        INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed)
        VALUES (event_key, thread, CASE WHEN review THEN 'needs_review' ELSE category END,
            CASE WHEN cardinality(ids) = 1 THEN ids[1] END, true)
        ON CONFLICT (gmail_id) DO UPDATE SET category = excluded.category,
            deal_id = excluded.deal_id, processed = true;
    END IF;
    outcome := jsonb_build_object('review', review, 'category', category, 'deal_ids', ids);
    UPDATE intake_events SET result = outcome WHERE source = origin AND event_id = event_key;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (CASE WHEN cardinality(ids) = 1 THEN ids[1] END, 'intake', 'classify',
        jsonb_build_object('source', origin, 'event_id', event_key), outcome);
    RETURN outcome;
END
$$;

ALTER TABLE aviation.intake_events ADD COLUMN draft_claimed_at timestamptz;
