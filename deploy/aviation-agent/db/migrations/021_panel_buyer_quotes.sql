CREATE FUNCTION aviation.panel_buyer_quotes(target_deal bigint)
RETURNS TABLE (id bigint, version integer, currency text, cost text, price text, margin text,
    status text, export_approved_at timestamptz, invoice_ninja_quote_id text, gmail_draft_id text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT q.id,q.version,q.currency,q.cost::text,q.price::text,q.margin::text,q.status,
        q.export_approved_at,q.invoice_ninja_quote_id,q.gmail_draft_id
    FROM customer_quotes q WHERE q.deal_id=target_deal ORDER BY q.version DESC LIMIT 100;
$$;

CREATE FUNCTION aviation.panel_offer_exchange_rates(target_deal bigint)
RETURNS TABLE (id bigint, base text, quote text, rate text, observed_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT DISTINCT ON (x.base,x.quote) x.id,x.base,x.quote,x.rate::text,x.observed_at
    FROM exchange_rates x
    WHERE x.observed_at<=now() AND EXISTS (
        SELECT FROM supplier_quotes q JOIN rfqs r ON r.id=q.rfq_id
        WHERE r.deal_id=target_deal AND q.currency=x.base
    )
    ORDER BY x.base,x.quote,x.observed_at DESC,x.id DESC;
$$;

CREATE FUNCTION aviation.approve_panel_buyer_quote(target_deal bigint, target_quote bigint, reviewer text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE candidate customer_quotes%ROWTYPE;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$' THEN RETURN NULL; END IF;
    PERFORM 1 FROM deals WHERE id=target_deal AND status IN ('quotes_received','quoted') FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT * INTO candidate FROM customer_quotes WHERE id=target_quote AND deal_id=target_deal FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    IF candidate.export_approved_at IS NOT NULL THEN RETURN candidate.id; END IF;
    IF candidate.status<>'draft' OR candidate.request_key IS NULL OR candidate.supplier_quote_id IS NULL
        OR NOT EXISTS (SELECT FROM margin_rules WHERE id=candidate.margin_rule_id AND approved)
        OR aviation.quote_margin_input(target_deal,candidate.supplier_quote_id,candidate.currency,
            scale(candidate.price),candidate.exchange_rate_id) IS NULL THEN RETURN NULL; END IF;
    UPDATE customer_quotes SET export_approved_at=now(),export_approved_by=reviewer WHERE id=target_quote;
    INSERT INTO audit_log(deal_id,actor,action,input)
    VALUES(target_deal,reviewer,'buyer_quote_approved',jsonb_build_object('quote_id',target_quote,'version',candidate.version));
    RETURN target_quote;
END
$$;

REVOKE EXECUTE ON FUNCTION aviation.panel_buyer_quotes(bigint), aviation.panel_offer_exchange_rates(bigint),
    aviation.approve_panel_buyer_quote(bigint,bigint,text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname='aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_buyer_quotes(bigint), aviation.panel_offer_exchange_rates(bigint),
            aviation.approve_panel_buyer_quote(bigint,bigint,text) TO aviation_quote;
    END IF;
END
$$;
