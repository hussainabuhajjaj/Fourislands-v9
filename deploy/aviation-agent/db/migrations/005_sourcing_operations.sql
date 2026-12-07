ALTER TABLE aviation.rfqs ADD COLUMN last_follow_up_at timestamptz;

CREATE TABLE aviation.supplier_rfq_replies (
    gmail_id text PRIMARY KEY CHECK (btrim(gmail_id) <> ''),
    rfq_id bigint NOT NULL REFERENCES aviation.rfqs,
    outcome text NOT NULL CHECK (outcome IN ('no_bid', 'out_of_stock')),
    received_at timestamptz NOT NULL DEFAULT now()
);

CREATE FUNCTION aviation.record_supplier_reply(target_rfq bigint, message_id text, sender_email text, reply_outcome text)
RETURNS bigint
LANGUAGE sql
SET search_path = pg_catalog, aviation
AS $$
    WITH accepted AS (
        INSERT INTO supplier_rfq_replies (gmail_id, rfq_id, outcome)
        SELECT message_id, r.id, reply_outcome
        FROM rfqs r JOIN contacts c ON c.id = r.supplier_id
        WHERE r.id = target_rfq AND r.sent_at IS NOT NULL
          AND c.type = 'supplier' AND c.email = lower(btrim(sender_email))
        ON CONFLICT (gmail_id) DO NOTHING
        RETURNING rfq_id, outcome
    ), updated AS (
        UPDATE rfqs r SET status = a.outcome
        FROM accepted a WHERE r.id = a.rfq_id AND r.status = 'sent'
        RETURNING r.deal_id, r.id, r.status
    )
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    SELECT deal_id, 'sourcing', 'supplier_reply', jsonb_build_object('gmail_id', message_id),
           jsonb_build_object('rfq_id', id, 'outcome', status)
    FROM updated
    RETURNING (output->>'rfq_id')::bigint;
$$;

CREATE FUNCTION aviation.due_supplier_follow_ups(
    delay_days integer, maximum_follow_ups integer, as_of timestamptz DEFAULT now()
) RETURNS TABLE (rfq_id bigint, deal_id bigint, supplier_email text, follow_up_number integer)
LANGUAGE sql STABLE
SET search_path = pg_catalog, aviation
AS $$
    SELECT r.id, r.deal_id, c.email, r.follow_up_count + 1
    FROM rfqs r JOIN contacts c ON c.id = r.supplier_id
    JOIN deals d ON d.id = r.deal_id
    WHERE r.status = 'sent' AND r.sent_at IS NOT NULL AND d.status = 'rfq_sent'
      AND delay_days > 0 AND r.follow_up_count < maximum_follow_ups
      AND coalesce(r.last_follow_up_at, r.sent_at) <= as_of - make_interval(days => delay_days)
    ORDER BY coalesce(r.last_follow_up_at, r.sent_at), r.id;
$$;

CREATE FUNCTION aviation.record_supplier_follow_up(target_rfq bigint, follow_up_number integer)
RETURNS bigint
LANGUAGE sql
SET search_path = pg_catalog, aviation
AS $$
    WITH updated AS (
        UPDATE rfqs SET follow_up_count = follow_up_number, last_follow_up_at = now()
        WHERE id = target_rfq AND status = 'sent' AND sent_at IS NOT NULL
          AND follow_up_count = follow_up_number - 1
        RETURNING id, deal_id
    )
    INSERT INTO audit_log (deal_id, actor, action, output)
    SELECT deal_id, 'sourcing', 'supplier_follow_up',
           jsonb_build_object('rfq_id', id, 'follow_up_number', follow_up_number)
    FROM updated
    RETURNING (output->>'rfq_id')::bigint;
$$;

CREATE TABLE aviation.owned_stock (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    part_id bigint NOT NULL REFERENCES aviation.parts,
    lot_reference text NOT NULL UNIQUE CHECK (btrim(lot_reference) <> ''),
    available_quantity integer NOT NULL CHECK (available_quantity >= 0),
    condition text NOT NULL,
    certificates text[] NOT NULL DEFAULT '{}'
);

CREATE FUNCTION aviation.find_owned_stock(requested_part text)
RETURNS SETOF aviation.owned_stock
LANGUAGE sql STABLE
SET search_path = pg_catalog, aviation
AS $$
    SELECT s.* FROM owned_stock s JOIN parts p ON p.id = s.part_id
    WHERE p.part_number = upper(regexp_replace(requested_part, '[[:space:]-]', '', 'g'))
      AND s.available_quantity > 0
    ORDER BY s.id;
$$;

CREATE FUNCTION aviation.find_historical_buyers(requested_part text)
RETURNS TABLE (buyer_id bigint, company text, email text, previous_deals bigint)
LANGUAGE sql STABLE
SET search_path = pg_catalog, aviation
AS $$
    SELECT c.id, c.company, c.email, count(*)
    FROM contacts c JOIN deals d ON d.buyer_id = c.id JOIN parts p ON p.id = d.part_id
    WHERE c.type = 'buyer' AND d.status NOT IN ('needs_review', 'cancelled')
      AND p.part_number = upper(regexp_replace(requested_part, '[[:space:]-]', '', 'g'))
    GROUP BY c.id ORDER BY count(*) DESC, c.id;
$$;

REVOKE EXECUTE ON FUNCTION aviation.record_supplier_reply(bigint, text, text, text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION aviation.due_supplier_follow_ups(integer, integer, timestamptz) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION aviation.record_supplier_follow_up(bigint, integer) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION aviation.find_owned_stock(text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION aviation.find_historical_buyers(text) FROM PUBLIC;
