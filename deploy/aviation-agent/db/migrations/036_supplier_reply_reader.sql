-- Supplier replies to sent RFQs, read by an agent. The mailbox agent (029) links the mail to its deal; the reader
-- extracts what the supplier wrote and this file decides what it means: a stated price becomes a supplier offer
-- (flagged for the operator whenever a material term is missing), a decline closes the RFQ, anything else waits
-- for the operator. Each message is read once.
ALTER TABLE aviation.supplier_quotes ADD COLUMN supplier_note text CHECK (length(supplier_note) <= 300);

CREATE TABLE aviation.supplier_reply_reviews (
    gmail_id text PRIMARY KEY REFERENCES aviation.email_messages,
    deal_id bigint NOT NULL REFERENCES aviation.deals,
    rfq_id bigint REFERENCES aviation.rfqs,
    outcome text NOT NULL DEFAULT 'claimed'
        CHECK (outcome IN ('claimed', 'quote', 'quote_needs_review', 'declined', 'needs_review', 'failed', 'not_eligible')),
    quote_id bigint REFERENCES aviation.supplier_quotes,
    note text CHECK (length(note) <= 300),
    claimed_at timestamptz NOT NULL DEFAULT now(),
    reviewed_at timestamptz
);

-- Same as 013, except mail the mailbox agent already filed as supplier mail can become the quote's message.
CREATE OR REPLACE FUNCTION aviation.record_verified_supplier_quote(
    target_rfq bigint, message_id text, message_thread text, sender_email text, parsed jsonb
) RETURNS TABLE (quote_id bigint, needs_review boolean)
LANGUAGE plpgsql
SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    linked_deal bigint;
    stored supplier_quotes%ROWTYPE;
    reasons text[];
BEGIN
    SELECT r.deal_id INTO linked_deal FROM rfqs r JOIN contacts c ON c.id = r.supplier_id
    WHERE r.id = target_rfq AND r.sent_at IS NOT NULL AND r.status IN ('sent', 'quoted')
      AND c.type = 'supplier' AND c.email = lower(btrim(sender_email));
    IF linked_deal IS NULL THEN RETURN; END IF;

    PERFORM id FROM deals WHERE id = linked_deal FOR UPDATE;
    SELECT * INTO stored FROM supplier_quotes WHERE rfq_id = target_rfq AND raw_email_id = message_id;
    IF FOUND THEN
        RETURN QUERY SELECT stored.id, cardinality(stored.review_reasons) > 0;
        RETURN;
    END IF;

    INSERT INTO email_messages (gmail_id, thread_id, category, deal_id)
    VALUES (message_id, message_thread, 'supplier_quote', linked_deal)
    ON CONFLICT (gmail_id) DO NOTHING;
    UPDATE email_messages SET category = 'supplier_quote', deal_id = linked_deal
    WHERE gmail_id = message_id AND thread_id = message_thread
      AND (category = 'supplier_quote' OR category = 'supplier_mail') AND (deal_id IS NULL OR deal_id = linked_deal);
    IF NOT EXISTS (
        SELECT 1 FROM email_messages WHERE gmail_id = message_id AND thread_id = message_thread
          AND category = 'supplier_quote' AND deal_id = linked_deal
    ) OR EXISTS (SELECT 1 FROM supplier_quotes WHERE raw_email_id = message_id) THEN
        RETURN;
    END IF;

    reasons := ARRAY(SELECT jsonb_array_elements_text(parsed->'review_reasons'));
    INSERT INTO supplier_quotes (rfq_id, price, currency, condition, certs_offered, moq,
        valid_until, raw_email_id, confidence, review_reasons)
    VALUES (target_rfq, (parsed->>'price')::numeric, upper(parsed->>'currency'), parsed->>'condition',
        ARRAY(SELECT jsonb_array_elements_text(parsed->'certs_offered')), (parsed->>'moq')::integer,
        (parsed->>'valid_until')::timestamptz, message_id, (parsed->>'confidence')::numeric, reasons)
    RETURNING * INTO stored;

    IF cardinality(reasons) = 0 THEN
        UPDATE deals SET status = 'quotes_received' WHERE id = linked_deal AND status = 'rfq_sent';
        UPDATE rfqs SET status = 'quoted' WHERE id = target_rfq AND status = 'sent';
    END IF;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (linked_deal, 'quote', 'supplier_quote_ingested', jsonb_build_object('gmail_id', message_id),
        jsonb_build_object('quote_id', stored.id, 'review_reasons', reasons));
    RETURN QUERY SELECT stored.id, cardinality(reasons) > 0;
END
$$;

-- Supplier mail linked to a deal that has a sent RFQ, claimed once, only in draft or send mode.
CREATE FUNCTION aviation.claim_supplier_replies(batch integer)
RETURNS TABLE (gmail_id text, deal_id bigint)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    INSERT INTO supplier_reply_reviews (gmail_id, deal_id)
    SELECT m.gmail_id, m.deal_id FROM email_messages m JOIN deals d ON d.id = m.deal_id
    WHERE m.category = 'supplier_mail' AND d.status IN ('rfq_sent', 'quotes_received')
      AND (SELECT c.mode FROM aviation.agent_control() c) IN ('draft', 'send')
      AND EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id AND r.sent_at IS NOT NULL AND r.status IN ('sent', 'quoted'))
      AND NOT EXISTS (SELECT FROM supplier_reply_reviews v WHERE v.gmail_id = m.gmail_id)
    ORDER BY m.gmail_id LIMIT least(greatest(batch, 1), 10)
    ON CONFLICT DO NOTHING
    RETURNING supplier_reply_reviews.gmail_id, supplier_reply_reviews.deal_id;
$$;

-- reply is what the reader found, each value already checked against the supplier's own text:
-- {outcome: quote|declined|question|other, decline: no_stock|will_not_quote|null, price, currency, price_basis: each|total|null,
--  condition, certificates[], lead_time_days, quantity_available, moq, note}.
CREATE FUNCTION aviation.record_supplier_reply_reading(target_gmail text, thread text, sender text, reply jsonb, failure text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    review supplier_reply_reviews%ROWTYPE;
    wanted deals%ROWTYPE;
    target_rfq bigint;
    rfq_email text;
    reasons text[] := '{}';
    offered text[];
    new_quote bigint;
    flagged boolean;
    whole text := '^\d{1,9}$';
    result text;
    remark text := left(nullif(btrim(reply->>'note'), ''), 300);
BEGIN
    SELECT * INTO review FROM supplier_reply_reviews WHERE gmail_id = target_gmail AND outcome = 'claimed' FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT * INTO wanted FROM deals WHERE id = review.deal_id;
    sender := lower(btrim(coalesce(sender, '')));
    SELECT r.id, c.email INTO target_rfq, rfq_email FROM rfqs r JOIN contacts c ON c.id = r.supplier_id
    WHERE r.deal_id = review.deal_id AND r.sent_at IS NOT NULL AND r.status IN ('sent', 'quoted')
      AND c.type = 'supplier' AND c.email = sender
    ORDER BY r.id LIMIT 1;
    -- A colleague at the same company often answers (RFQ to parts@, reply from stores@). The mail is already linked to
    -- this deal, so accept the company's domain when exactly one open RFQ on the deal went there; never a free-mail domain.
    IF target_rfq IS NULL AND sender ~ '^[^@[:space:]]+@[^@[:space:]]+$'
       AND split_part(sender, '@', 2) NOT IN ('gmail.com', 'googlemail.com', 'outlook.com', 'hotmail.com', 'live.com',
           'yahoo.com', 'icloud.com', 'aol.com', 'proton.me', 'protonmail.com') THEN
        SELECT min(r.id), min(c.email) INTO target_rfq, rfq_email FROM rfqs r JOIN contacts c ON c.id = r.supplier_id
        WHERE r.deal_id = review.deal_id AND r.sent_at IS NOT NULL AND r.status IN ('sent', 'quoted')
          AND c.type = 'supplier' AND split_part(c.email, '@', 2) = split_part(sender, '@', 2)
        HAVING count(*) = 1;
        IF target_rfq IS NOT NULL THEN reasons := array_append(reasons, 'colleague_address'); END IF;
    END IF;

    IF failure IS NOT NULL OR reply IS NULL THEN
        result := 'failed'; remark := left(coalesce(failure, 'nothing read'), 300);
    ELSIF target_rfq IS NULL THEN
        result := 'not_eligible'; remark := 'sender has no open RFQ on this deal (it may already be closed)';
    ELSIF reply->>'outcome' = 'declined' THEN
        PERFORM aviation.record_supplier_reply(target_rfq, target_gmail, rfq_email,
            CASE WHEN reply->>'decline' = 'no_stock' THEN 'out_of_stock' ELSE 'no_bid' END);
        result := 'declined';
    ELSIF reply->>'outcome' = 'quote' AND reply->>'price' ~ '^\d{1,12}(\.\d{1,4})?$' THEN
        offered := ARRAY(SELECT upper(btrim(x)) FROM jsonb_array_elements_text(coalesce(reply->'certificates', '[]')) x
                         WHERE btrim(x) <> '');
        -- Flag every material term the supplier left open; a flagged offer cannot be priced until the operator checks it.
        IF coalesce(reply->>'currency', '') !~ '^[A-Z]{3}$' THEN reasons := array_append(reasons, 'currency'); END IF;
        IF reply->>'price_basis' IS DISTINCT FROM 'each' THEN reasons := array_append(reasons, 'price_basis'); END IF;
        IF coalesce(reply->>'condition', '') !~ '^(NE|NS|OH|SV|AR)$' THEN
            reasons := array_append(reasons, 'condition');
        ELSIF reply->>'condition' <> upper(wanted.condition) AND NOT reply->>'condition' = ANY (wanted.alternate_conditions) THEN
            reasons := array_append(reasons, 'condition_not_accepted');
        END IF;
        IF cardinality(offered) = 0 THEN
            reasons := array_append(reasons, 'certificates');
        ELSIF EXISTS (SELECT FROM unnest(wanted.certs_required) c
                      WHERE NOT EXISTS (SELECT FROM unnest(offered) o WHERE position(upper(c) IN o) > 0)) THEN
            reasons := array_append(reasons, 'certificates_missing');
        END IF;
        IF reply->>'quantity_available' ~ whole AND (reply->>'quantity_available')::integer < wanted.qty THEN reasons := array_append(reasons, 'quantity'); END IF;
        IF remark IS NOT NULL THEN reasons := array_append(reasons, 'supplier_note'); END IF;

        SELECT q.quote_id, q.needs_review INTO new_quote, flagged FROM aviation.record_verified_supplier_quote(target_rfq, target_gmail, thread, rfq_email,
            jsonb_build_object('price', reply->>'price', 'currency', reply->>'currency', 'condition', reply->>'condition',
                'certs_offered', to_jsonb(offered),
                'moq', CASE WHEN reply->>'moq' ~ whole AND (reply->>'moq')::integer > 0 THEN reply->>'moq' END, 'valid_until', NULL,
                'confidence', CASE WHEN cardinality(reasons) = 0 THEN '1' ELSE '0' END, 'review_reasons', to_jsonb(reasons))) q;
        IF new_quote IS NULL THEN
            result := 'not_eligible'; remark := 'quote could not be recorded';
        ELSE
            UPDATE supplier_quotes SET supplier_note = remark,
                lead_time_days = CASE WHEN reply->>'lead_time_days' ~ whole THEN (reply->>'lead_time_days')::integer END
            WHERE id = new_quote;
            result := CASE WHEN flagged THEN 'quote_needs_review' ELSE 'quote' END;
        END IF;
    ELSE
        result := 'needs_review';  -- a question, an acknowledgement, or a price without its number
    END IF;

    UPDATE supplier_reply_reviews SET outcome = result, rfq_id = target_rfq, quote_id = new_quote,
        note = left(remark, 300), reviewed_at = now()
    WHERE gmail_id = target_gmail;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (review.deal_id, 'agent:supplier-replies',
        CASE WHEN result IN ('quote', 'declined') THEN 'supplier_reply_recorded'
             WHEN result = 'not_eligible' THEN 'supplier_reply_skipped' ELSE 'supplier_reply_needs_review' END,
        jsonb_build_object('gmail_id', target_gmail, 'rfq_id', target_rfq, 'sender', sender),
        jsonb_build_object('outcome', result, 'quote_id', new_quote, 'review_reasons', reasons, 'note', left(remark, 300)));
    RETURN result;
END
$$;

-- Same as 020, plus the supplier's own note (a question or a condition of the offer) next to the flags.
CREATE OR REPLACE FUNCTION aviation.panel_supplier_offers(target_deal bigint)
RETURNS TABLE (id bigint, rfq_id bigint, supplier text, price text, currency text, condition text,
    lead_time_days integer, certificates text, moq integer, valid_until timestamptz, review_reasons text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT q.id,r.id,c.company,q.price::text,q.currency,q.condition,q.lead_time_days,
        array_to_string(q.certs_offered,', '),q.moq,q.valid_until,
        nullif(concat_ws(' · ', nullif(array_to_string(q.review_reasons,', '), ''), 'Supplier: ' || q.supplier_note), '')
    FROM supplier_quotes q JOIN rfqs r ON r.id=q.rfq_id JOIN contacts c ON c.id=r.supplier_id
    WHERE r.deal_id=target_deal ORDER BY q.id DESC;
$$;

REVOKE ALL ON FUNCTION aviation.claim_supplier_replies(integer),
    aviation.record_supplier_reply_reading(text, text, text, jsonb, text) FROM PUBLIC;
DO $$
BEGIN
    -- The agents log in as aviation_sourcing locally and as aviation_intake on the server (031).
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_sourcing') THEN
        GRANT EXECUTE ON FUNCTION aviation.claim_supplier_replies(integer),
            aviation.record_supplier_reply_reading(text, text, text, jsonb, text) TO aviation_sourcing;
    END IF;
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_intake') THEN
        GRANT EXECUTE ON FUNCTION aviation.claim_supplier_replies(integer),
            aviation.record_supplier_reply_reading(text, text, text, jsonb, text) TO aviation_intake;
    END IF;
END
$$;
