CREATE TABLE aviation.invoice_ninja_clients (
    buyer_id bigint NOT NULL REFERENCES aviation.contacts,
    currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    client_id text CHECK (client_id ~ '^[A-Za-z0-9_-]{1,128}$'),
    creation_claimed_at timestamptz,
    currency_id text NOT NULL CHECK (currency_id ~ '^[1-9][0-9]*$'),
    approved_at timestamptz NOT NULL,
    PRIMARY KEY (buyer_id, currency)
);

CREATE FUNCTION aviation.customer_quote_export_input(target_quote bigint)
RETURNS TABLE (
    id bigint, quote_number text, buyer_id bigint, buyer_email text, buyer_company text, part_number text,
    quantity integer, price text, currency text, client_id text, currency_id text,
    invoice_ninja_quote_id text, gmail_draft_id text
)
LANGUAGE sql STABLE
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT q.id, 'FI-' || q.deal_id || '-V' || q.version, c.id, c.email, c.company,
           coalesce(p.aliases[1], p.part_number), d.qty, q.price::text,
           q.currency, m.client_id, m.currency_id, q.invoice_ninja_quote_id, q.gmail_draft_id
    FROM customer_quotes q JOIN deals d ON d.id = q.deal_id
    JOIN parts p ON p.id = d.part_id JOIN contacts c ON c.id = d.buyer_id
    JOIN invoice_ninja_clients m ON m.buyer_id = d.buyer_id AND m.currency = q.currency
    WHERE q.id = target_quote AND q.status = 'draft' AND q.request_key IS NOT NULL
      AND q.export_approved_at IS NOT NULL
      AND d.status IN ('quotes_received','quoted') AND c.type = 'buyer';
$$;

REVOKE EXECUTE ON FUNCTION aviation.customer_quote_export_input(bigint) FROM PUBLIC;

CREATE FUNCTION aviation.claim_invoice_ninja_client(target_buyer bigint, target_currency text)
RETURNS boolean LANGUAGE sql
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH claimed AS (
        UPDATE invoice_ninja_clients SET creation_claimed_at = now()
        WHERE buyer_id = target_buyer AND currency = target_currency
          AND client_id IS NULL AND creation_claimed_at IS NULL
        RETURNING buyer_id
    )
    SELECT EXISTS (SELECT FROM claimed);
$$;

CREATE FUNCTION aviation.record_invoice_ninja_client(target_buyer bigint, target_currency text, external_client_id text)
RETURNS bigint LANGUAGE sql
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    UPDATE invoice_ninja_clients SET client_id = external_client_id
    WHERE buyer_id = target_buyer AND currency = target_currency
      AND external_client_id ~ '^[A-Za-z0-9_-]{1,128}$'
      AND (client_id IS NULL OR client_id = external_client_id)
    RETURNING buyer_id;
$$;

REVOKE EXECUTE ON FUNCTION aviation.claim_invoice_ninja_client(bigint, text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION aviation.record_invoice_ninja_client(bigint, text, text) FROM PUBLIC;
