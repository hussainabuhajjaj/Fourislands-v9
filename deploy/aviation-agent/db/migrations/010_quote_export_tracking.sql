ALTER TABLE aviation.customer_quotes
    ADD COLUMN invoice_ninja_claimed_at timestamptz,
    ADD COLUMN gmail_claimed_at timestamptz,
    ADD COLUMN gmail_draft_id text UNIQUE,
    ADD COLUMN export_approved_at timestamptz,
    ADD COLUMN export_approved_by text,
    ADD CONSTRAINT customer_quote_export_approval CHECK (
        (export_approved_at IS NULL AND export_approved_by IS NULL)
        OR (export_approved_at IS NOT NULL AND btrim(coalesce(export_approved_by, '')) <> '')
    );

CREATE FUNCTION aviation.claim_customer_quote_export(target_quote bigint)
RETURNS TABLE (
    id bigint, quote_number text, buyer_id bigint, buyer_email text,
    part_number text, quantity integer, price text, currency text
)
LANGUAGE sql
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH claimed AS (
        UPDATE customer_quotes q SET invoice_ninja_claimed_at = now()
        FROM deals d WHERE q.id = target_quote AND d.id = q.deal_id
          AND d.status IN ('quotes_received', 'quoted')
          AND q.status = 'draft' AND q.request_key IS NOT NULL
          AND q.export_approved_at IS NOT NULL
          AND q.invoice_ninja_claimed_at IS NULL AND q.invoice_ninja_quote_id IS NULL
        RETURNING q.*
    )
    SELECT q.id, 'FI-' || q.deal_id || '-V' || q.version, d.buyer_id, c.email,
           coalesce(p.aliases[1], p.part_number), d.qty, q.price::text, q.currency
    FROM claimed q JOIN deals d ON d.id = q.deal_id
    JOIN parts p ON p.id = d.part_id JOIN contacts c ON c.id = d.buyer_id;
$$;

CREATE FUNCTION aviation.record_customer_quote_export(target_quote bigint, external_quote_id text)
RETURNS bigint
LANGUAGE sql
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    UPDATE customer_quotes SET invoice_ninja_quote_id = external_quote_id
    WHERE id = target_quote AND invoice_ninja_claimed_at IS NOT NULL
      AND external_quote_id ~ '^[A-Za-z0-9_-]{1,128}$'
      AND (invoice_ninja_quote_id IS NULL OR invoice_ninja_quote_id = external_quote_id)
    RETURNING id;
$$;

CREATE FUNCTION aviation.claim_customer_quote_gmail(target_quote bigint)
RETURNS boolean
LANGUAGE sql
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH claimed AS (
        UPDATE customer_quotes q SET gmail_claimed_at = now()
        FROM deals d WHERE q.id = target_quote AND d.id = q.deal_id
          AND d.status IN ('quotes_received', 'quoted')
          AND q.status = 'draft' AND q.invoice_ninja_quote_id IS NOT NULL
          AND q.export_approved_at IS NOT NULL
          AND q.gmail_claimed_at IS NULL AND q.gmail_draft_id IS NULL
        RETURNING q.id
    )
    SELECT EXISTS (SELECT FROM claimed);
$$;

CREATE FUNCTION aviation.record_customer_quote_gmail(target_quote bigint, external_draft_id text)
RETURNS bigint
LANGUAGE sql
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH recorded AS (
        UPDATE customer_quotes SET gmail_draft_id = external_draft_id
        WHERE id = target_quote AND gmail_claimed_at IS NOT NULL
          AND external_draft_id ~ '^[A-Za-z0-9_-]{1,128}$' AND gmail_draft_id IS NULL
        RETURNING id, deal_id
    ), queued AS (
        INSERT INTO approvals (deal_id, message_type, gmail_draft_id)
        SELECT deal_id, 'customer_quote', external_draft_id FROM recorded
    )
    SELECT id FROM recorded
    UNION ALL
    SELECT id FROM customer_quotes WHERE id = target_quote AND gmail_draft_id = external_draft_id;
$$;

REVOKE EXECUTE ON FUNCTION aviation.claim_customer_quote_export(bigint) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION aviation.record_customer_quote_export(bigint, text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION aviation.claim_customer_quote_gmail(bigint) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION aviation.record_customer_quote_gmail(bigint, text) FROM PUBLIC;
