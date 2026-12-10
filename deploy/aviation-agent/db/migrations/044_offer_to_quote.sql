-- From supplier offer to buyer quote with fewer hand steps (decided 7 December 2026):
-- 1. The operator can accept a colleague's address (RFQ to parts@, reply from stores@) on an offer.
-- 3. A rejected approval's Gmail draft is deleted, so old drafts do not pile up in supplier threads.
-- 6. An RFQ without any reply after 3 days gets a polite chase draft (at most 2), queued for approval.
-- 7. A clean offer the buyer's target allows is priced into a buyer quote draft (margin rules in Laravel),
--    which waits for the operator's approval like a hand-priced one.

-- 1 ------------------------------------------------------------------------------------------------------------
CREATE FUNCTION aviation.accept_offer_sender(target_deal bigint, target_offer bigint, actor text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    offer supplier_quotes%ROWTYPE;
    target_rfq bigint;
BEGIN
    IF actor IS NULL OR actor !~ '^admin:[1-9][0-9]*$' THEN RETURN NULL; END IF;
    SELECT q.* INTO offer FROM supplier_quotes q JOIN rfqs r ON r.id = q.rfq_id
    WHERE q.id = target_offer AND r.deal_id = target_deal AND 'colleague_address' = ANY (q.review_reasons)
    FOR UPDATE OF q;
    IF NOT FOUND THEN RETURN NULL; END IF;
    UPDATE supplier_quotes SET review_reasons = array_remove(review_reasons, 'colleague_address'),
        confidence = CASE WHEN review_reasons = '{colleague_address}' THEN 1 ELSE confidence END
    WHERE id = offer.id RETURNING * INTO offer;
    IF cardinality(offer.review_reasons) = 0 THEN
        UPDATE rfqs SET status = 'quoted' WHERE id = offer.rfq_id AND status = 'sent';
        UPDATE deals SET status = 'quotes_received' WHERE id = target_deal AND status = 'rfq_sent';
    END IF;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (target_deal, actor, 'supplier_sender_accepted', jsonb_build_object('quote_id', offer.id, 'rfq_id', offer.rfq_id),
        jsonb_build_object('review_reasons', offer.review_reasons));
    RETURN offer.id;
END
$$;

-- 3 ------------------------------------------------------------------------------------------------------------
ALTER TABLE aviation.approvals
    ADD COLUMN draft_cleanup text CHECK (draft_cleanup IN ('skipped', 'deleted', 'gone', 'failed')),
    ADD COLUMN draft_cleanup_claimed_at timestamptz;
-- Drafts rejected before this change may still be in use by hand; leave them alone.
UPDATE aviation.approvals SET draft_cleanup = 'skipped' WHERE status = 'rejected';

CREATE FUNCTION aviation.claim_rejected_drafts(batch integer)
RETURNS TABLE (id bigint, gmail_draft_id text)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    UPDATE approvals a SET draft_cleanup_claimed_at = now()
    WHERE a.id IN (
        SELECT x.id FROM approvals x
        WHERE x.status = 'rejected' AND x.sent_at IS NULL AND x.draft_cleanup IS NULL
          AND x.gmail_draft_id ~ '^[A-Za-z0-9_-]{1,128}$'
          AND (SELECT c.mode FROM aviation.agent_control() c) IN ('draft', 'send')
          AND (x.draft_cleanup_claimed_at IS NULL OR x.draft_cleanup_claimed_at < now() - interval '15 minutes')
        ORDER BY x.id LIMIT least(greatest(batch, 1), 20) FOR UPDATE SKIP LOCKED)
    RETURNING a.id, a.gmail_draft_id;
$$;

-- http_status: Gmail's answer to DELETE drafts/{id}; 204 deleted, 404 already gone, anything else failed.
CREATE FUNCTION aviation.record_draft_cleanup(target_approval bigint, http_status integer)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    outcome text := CASE WHEN http_status BETWEEN 200 AND 299 THEN 'deleted' WHEN http_status = 404 THEN 'gone' ELSE 'failed' END;
    recorded approvals%ROWTYPE;
BEGIN
    UPDATE approvals SET draft_cleanup = outcome
    WHERE id = target_approval AND draft_cleanup IS NULL AND draft_cleanup_claimed_at IS NOT NULL
    RETURNING * INTO recorded;
    IF NOT FOUND THEN RETURN NULL; END IF;
    INSERT INTO audit_log (deal_id, actor, action, output)
    VALUES (recorded.deal_id, 'agent:sender', CASE WHEN outcome = 'failed' THEN 'draft_cleanup_failed' ELSE 'draft_discarded' END,
        jsonb_build_object('approval_id', recorded.id, 'gmail_draft_id', recorded.gmail_draft_id, 'http_status', http_status));
    RETURN outcome;
END
$$;

-- 6 ------------------------------------------------------------------------------------------------------------
ALTER TABLE aviation.rfqs ADD COLUMN chase_claimed_at timestamptz;

CREATE FUNCTION aviation.supplier_chase_body(target_rfq bigint)
RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT concat_ws(E'\n',
        'Hello,', '',
        'We are following up on our request for quotation for part number ' || coalesce(p.aliases[1], p.part_number)
            || ' (RFQ ' || r.id || '), quantity ' || d.qty || ', sent on ' || to_char(r.sent_at AT TIME ZONE 'UTC', 'FMDD Mon YYYY') || '.',
        '',
        'Could you let us know your price, condition, certificates and lead time? If you cannot supply it, a short reply is also helpful.',
        E'\n' || (SELECT signature FROM agent_controls WHERE id = 1))
    FROM rfqs r JOIN deals d ON d.id = r.deal_id JOIN parts p ON p.id = d.part_id
    WHERE r.id = target_rfq;
$$;

-- RFQs sent at least 3 days ago (or 3 days after the last chase) with no reply read, at most 2 chases each.
-- gmail_message_id is our sent RFQ, so the chase is drafted in the same thread.
CREATE FUNCTION aviation.claim_supplier_chases(batch integer)
RETURNS TABLE (rfq_id bigint, deal_id bigint, supplier_email text, gmail_message_id text, body text)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH claimed AS (
        UPDATE rfqs r SET chase_claimed_at = now()
        WHERE r.id IN (
            SELECT x.id FROM rfqs x JOIN deals d ON d.id = x.deal_id
            JOIN approvals a ON a.gmail_draft_id = x.gmail_draft_id AND a.message_type = 'supplier_rfq'
            WHERE x.status = 'sent' AND x.sent_at IS NOT NULL AND a.gmail_message_id IS NOT NULL
              AND d.status IN ('rfq_sent', 'quotes_received') AND x.follow_up_count < 2
              AND coalesce(x.last_follow_up_at, x.sent_at) <= now() - interval '3 days'
              AND (x.chase_claimed_at IS NULL OR x.chase_claimed_at < now() - interval '15 minutes')
              AND (SELECT c.mode FROM aviation.agent_control() c) IN ('draft', 'send')
              AND NOT EXISTS (SELECT FROM supplier_reply_reviews v WHERE v.rfq_id = x.id)
              AND NOT EXISTS (SELECT FROM approvals p WHERE p.deal_id = x.deal_id AND p.message_type = 'supplier_chase'
                              AND p.status = 'pending')
            ORDER BY x.id LIMIT least(greatest(batch, 1), 10) FOR UPDATE OF x SKIP LOCKED)
        RETURNING r.id, r.deal_id, r.supplier_id, r.gmail_draft_id
    )
    SELECT c.id, c.deal_id, s.email, a.gmail_message_id, aviation.supplier_chase_body(c.id)
    FROM claimed c JOIN contacts s ON s.id = c.supplier_id
    JOIN approvals a ON a.gmail_draft_id = c.gmail_draft_id AND a.message_type = 'supplier_rfq';
$$;

CREATE FUNCTION aviation.record_supplier_chase_draft(target_rfq bigint, draft_id text)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    chased rfqs%ROWTYPE;
    queued bigint;
BEGIN
    IF draft_id IS NULL OR draft_id !~ '^[A-Za-z0-9_-]{1,128}$' THEN RETURN NULL; END IF;
    UPDATE rfqs SET follow_up_count = follow_up_count + 1, last_follow_up_at = now(), chase_claimed_at = NULL
    WHERE id = target_rfq AND chase_claimed_at IS NOT NULL AND status = 'sent'
    RETURNING * INTO chased;
    IF NOT FOUND THEN RETURN NULL; END IF;
    INSERT INTO approvals (deal_id, message_type, gmail_draft_id)
    VALUES (chased.deal_id, 'supplier_chase', draft_id) RETURNING id INTO queued;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (chased.deal_id, 'agent:supplier-replies', 'supplier_chase_drafted',
        jsonb_build_object('rfq_id', chased.id, 'chase_number', chased.follow_up_count),
        jsonb_build_object('approval_id', queued, 'gmail_draft_id', draft_id));
    RETURN queued;
END
$$;

-- 7 ------------------------------------------------------------------------------------------------------------
-- Same as 007, except an offer without a stated minimum order counts as no minimum: the supplier quoted our
-- requested quantity. The reader never invents an MOQ, so before this no agent-read offer could be priced.
CREATE OR REPLACE FUNCTION aviation.quote_margin_input(
    target_deal bigint, selected_quote bigint, target_currency text,
    currency_places integer, selected_rate bigint DEFAULT NULL
) RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT jsonb_build_object(
        'unit_cost', sq.price::text, 'quantity', d.qty, 'cost_currency', sq.currency,
        'quote_currency', target_currency, 'currency_places', currency_places,
        'buyer_id', d.buyer_id, 'condition', d.condition, 'aog', d.aog,
        'rules', coalesce((
            SELECT jsonb_agg(jsonb_build_object(
                'id', m.id, 'currency', m.currency, 'margin_rate', m.margin_rate::text,
                'min_cost', m.min_cost::text, 'max_cost', m.max_cost::text,
                'min_margin', m.min_margin::text, 'handling_fee', m.handling_fee::text,
                'freight_fee', m.freight_fee::text, 'buyer_id', m.buyer_id,
                'condition', m.condition, 'aog', m.aog
            ) ORDER BY m.id)
            FROM margin_rules m
            WHERE m.approved AND m.currency = target_currency
              AND (m.buyer_id IS NULL OR m.buyer_id = d.buyer_id)
              AND (m.condition IS NULL OR upper(m.condition) = upper(d.condition))
              AND (m.aog IS NULL OR m.aog = d.aog)
        ), '[]'::jsonb),
        'exchange_rate', CASE WHEN x.id IS NOT NULL THEN jsonb_build_object(
            'id', x.id, 'base', x.base, 'quote', x.quote, 'rate', x.rate::text
        ) END
    )
    FROM deals d
    JOIN rfqs r ON r.deal_id = d.id
    JOIN supplier_quotes sq ON sq.rfq_id = r.id AND sq.id = selected_quote
    LEFT JOIN exchange_rates x ON x.id = selected_rate
      AND x.base = sq.currency AND x.quote = target_currency AND x.observed_at <= now()
    WHERE d.id = target_deal AND d.status IN ('quotes_received', 'quoted')
      AND sq.confidence >= 0.75 AND sq.price IS NOT NULL AND sq.currency IS NOT NULL
      AND sq.valid_until > now() AND coalesce(sq.moq, 1) <= d.qty
      AND d.condition IS NOT NULL AND upper(sq.condition) = upper(d.condition)
      AND d.certs_required <@ sq.certs_offered
      AND ((sq.currency = target_currency AND selected_rate IS NULL) OR x.id IS NOT NULL);
$$;

ALTER TABLE aviation.supplier_quotes
    ADD COLUMN auto_quote_claimed_at timestamptz,
    ADD COLUMN auto_quote_result text CHECK (length(auto_quote_result) <= 300);

-- Per deal, the cheapest clean offer that can be priced, once, while the deal has no buyer quote yet.
-- With a buyer target in the offer's currency, only an offer at or under target / 1.15 (the 15% markup floor).
CREATE FUNCTION aviation.claim_auto_buyer_quotes(batch integer)
RETURNS TABLE (deal_id bigint, supplier_quote_id bigint, request_key text, quote_currency text, currency_places integer)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH best AS (
        SELECT DISTINCT ON (d.id) d.id AS deal, q.id AS offer
        FROM deals d JOIN rfqs r ON r.deal_id = d.id JOIN supplier_quotes q ON q.rfq_id = r.id
        WHERE d.status = 'quotes_received' AND cardinality(q.review_reasons) = 0
          AND (SELECT c.mode FROM aviation.agent_control() c) IN ('draft', 'send')
          AND NOT EXISTS (SELECT FROM customer_quotes cq WHERE cq.deal_id = d.id)
          AND aviation.quote_margin_input(d.id, q.id, q.currency, 2) IS NOT NULL
          AND (d.buyer_target_currency IS DISTINCT FROM q.currency
               OR q.price <= floor(d.buyer_target_unit_price / 1.15 * 100) / 100)
        ORDER BY d.id, q.price, q.id
    ), claimed AS (
        UPDATE supplier_quotes q SET auto_quote_claimed_at = now()
        FROM best b
        WHERE q.id = b.offer AND q.auto_quote_result IS NULL
          AND (q.auto_quote_claimed_at IS NULL OR q.auto_quote_claimed_at < now() - interval '15 minutes')
          AND q.id IN (SELECT offer FROM best ORDER BY deal LIMIT least(greatest(batch, 1), 10))
        RETURNING b.deal, q.id, q.currency
    )
    SELECT c.deal, c.id, 'auto-offer-' || c.id, c.currency, 2 FROM claimed c;
$$;

-- quote_id: the buyer quote version Laravel stored; failure: why it was not priced. Each offer is tried once.
CREATE FUNCTION aviation.record_auto_buyer_quote(target_offer bigint, quote_id bigint, failure text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    result text := CASE WHEN quote_id IS NOT NULL THEN 'drafted' ELSE 'failed: ' || left(coalesce(failure, 'no answer'), 290) END;
    target_deal bigint;
BEGIN
    UPDATE supplier_quotes q SET auto_quote_result = result
    FROM rfqs r WHERE r.id = q.rfq_id AND q.id = target_offer AND q.auto_quote_claimed_at IS NOT NULL
      AND q.auto_quote_result IS NULL
    RETURNING r.deal_id INTO target_deal;
    IF NOT FOUND THEN RETURN NULL; END IF;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (target_deal, 'agent:buyer-quotes', CASE WHEN quote_id IS NOT NULL THEN 'buyer_quote_drafted' ELSE 'buyer_quote_failed' END,
        jsonb_build_object('supplier_quote_id', target_offer), jsonb_build_object('quote_id', quote_id, 'result', result));
    RETURN result;
END
$$;

-- Grants --------------------------------------------------------------------------------------------------------
REVOKE ALL ON FUNCTION aviation.accept_offer_sender(bigint, bigint, text), aviation.claim_rejected_drafts(integer),
    aviation.record_draft_cleanup(bigint, integer), aviation.supplier_chase_body(bigint),
    aviation.claim_supplier_chases(integer), aviation.record_supplier_chase_draft(bigint, text),
    aviation.claim_auto_buyer_quotes(integer), aviation.record_auto_buyer_quote(bigint, bigint, text) FROM PUBLIC;
DO $$
DECLARE role_name text;
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.accept_offer_sender(bigint, bigint, text) TO aviation_quote;
    END IF;
    FOREACH role_name IN ARRAY ARRAY['aviation_sourcing', 'aviation_intake'] LOOP
        IF EXISTS (SELECT FROM pg_roles WHERE rolname = role_name) THEN
            EXECUTE format('GRANT EXECUTE ON FUNCTION aviation.claim_rejected_drafts(integer), '
                || 'aviation.record_draft_cleanup(bigint, integer), aviation.claim_supplier_chases(integer), '
                || 'aviation.record_supplier_chase_draft(bigint, text), aviation.claim_auto_buyer_quotes(integer), '
                || 'aviation.record_auto_buyer_quote(bigint, bigint, text) TO %I', role_name);
        END IF;
    END LOOP;
END
$$;
