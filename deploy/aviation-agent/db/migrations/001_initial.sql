CREATE SCHEMA aviation;
SET LOCAL search_path = aviation, pg_catalog;

CREATE TYPE deal_status AS ENUM (
    'new', 'needs_review', 'sourcing', 'rfq_sent', 'quotes_received', 'quoted',
    'po_received', 'shipping', 'delivered', 'lost', 'cancelled'
);

CREATE TABLE contacts (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    company text NOT NULL,
    email text NOT NULL CHECK (email = lower(btrim(email)) AND email <> ''),
    type text NOT NULL CHECK (type IN ('buyer', 'supplier')),
    notes text,
    trust_score numeric CHECK (trust_score BETWEEN 0 AND 1),
    UNIQUE (email, type)
);

CREATE TABLE parts (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    part_number text NOT NULL UNIQUE CHECK (part_number <> '' AND part_number = upper(part_number) AND part_number !~ '[[:space:]-]'),
    description text,
    aliases text[] NOT NULL DEFAULT '{}',
    manufacturer text
);

CREATE TABLE deals (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    buyer_id bigint NOT NULL REFERENCES contacts,
    part_id bigint NOT NULL REFERENCES parts,
    qty integer NOT NULL CHECK (qty > 0),
    condition text,
    certs_required text[] NOT NULL DEFAULT '{}',
    source text NOT NULL,
    source_request_id text NOT NULL CHECK (source_request_id <> ''),
    status deal_status NOT NULL DEFAULT 'new',
    deadline timestamptz,
    aog boolean NOT NULL DEFAULT false,
    gmail_thread_id text,
    UNIQUE (source, source_request_id, part_id)
);
CREATE INDEX deals_gmail_thread_idx ON deals (gmail_thread_id);

CREATE TABLE email_messages (
    gmail_id text PRIMARY KEY,
    thread_id text NOT NULL,
    category text,
    deal_id bigint REFERENCES deals,
    processed boolean NOT NULL DEFAULT false
);

CREATE TABLE rfqs (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    deal_id bigint NOT NULL REFERENCES deals,
    supplier_id bigint NOT NULL REFERENCES contacts,
    sent_at timestamptz,
    status text NOT NULL DEFAULT 'draft',
    follow_up_count integer NOT NULL DEFAULT 0 CHECK (follow_up_count >= 0),
    UNIQUE (deal_id, supplier_id)
);

CREATE TABLE supplier_quotes (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    rfq_id bigint NOT NULL REFERENCES rfqs,
    price numeric CHECK (price >= 0),
    currency text CHECK (currency ~ '^[A-Z]{3}$'),
    condition text,
    lead_time_days integer CHECK (lead_time_days >= 0),
    certs_offered text[] NOT NULL DEFAULT '{}',
    moq integer CHECK (moq > 0),
    valid_until timestamptz,
    raw_email_id text NOT NULL REFERENCES email_messages,
    confidence numeric NOT NULL CHECK (confidence BETWEEN 0 AND 1),
    UNIQUE (rfq_id, raw_email_id)
);

CREATE TABLE customer_quotes (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    deal_id bigint NOT NULL REFERENCES deals,
    version integer NOT NULL CHECK (version > 0),
    cost numeric NOT NULL CHECK (cost >= 0),
    margin numeric NOT NULL CHECK (margin >= 0),
    price numeric NOT NULL CHECK (price >= 0),
    currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    invoice_ninja_quote_id text UNIQUE,
    status text NOT NULL DEFAULT 'draft',
    UNIQUE (deal_id, version)
);

CREATE TABLE margin_rules (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    buyer_id bigint REFERENCES contacts,
    condition text,
    aog boolean,
    currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
    min_cost numeric NOT NULL DEFAULT 0 CHECK (min_cost >= 0),
    max_cost numeric CHECK (max_cost > min_cost),
    margin_rate numeric NOT NULL CHECK (margin_rate >= 0 AND margin_rate < 1),
    min_margin numeric NOT NULL DEFAULT 0 CHECK (min_margin >= 0),
    handling_fee numeric NOT NULL DEFAULT 0 CHECK (handling_fee >= 0),
    freight_fee numeric NOT NULL DEFAULT 0 CHECK (freight_fee >= 0)
);

CREATE TABLE shipments (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    deal_id bigint NOT NULL REFERENCES deals,
    carrier text,
    tracking_number text,
    ship_to text NOT NULL,
    status text NOT NULL DEFAULT 'pending',
    UNIQUE (carrier, tracking_number)
);

CREATE TABLE documents (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    deal_id bigint NOT NULL REFERENCES deals,
    type text NOT NULL CHECK (type IN ('8130-3', 'EASA Form 1', 'CoC', 'packing list', 'invoice')),
    file_link text NOT NULL,
    UNIQUE (deal_id, type, file_link)
);

CREATE TABLE audit_log (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    deal_id bigint REFERENCES deals,
    actor text NOT NULL,
    action text NOT NULL,
    occurred_at timestamptz NOT NULL DEFAULT now(),
    input jsonb,
    output jsonb,
    model text,
    cost numeric CHECK (cost >= 0),
    cost_currency text CHECK (cost_currency ~ '^[A-Z]{3}$'),
    CHECK ((cost IS NULL) = (cost_currency IS NULL))
);

CREATE TABLE approvals (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    deal_id bigint NOT NULL REFERENCES deals,
    message_type text NOT NULL,
    gmail_draft_id text NOT NULL UNIQUE,
    status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
    requested_at timestamptz NOT NULL DEFAULT now(),
    decided_at timestamptz,
    decided_by text,
    CHECK ((status = 'pending' AND decided_at IS NULL AND decided_by IS NULL)
        OR (status <> 'pending' AND decided_at IS NOT NULL AND decided_by IS NOT NULL))
);
