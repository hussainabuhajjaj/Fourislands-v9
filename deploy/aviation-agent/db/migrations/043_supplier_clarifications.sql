-- A supplier often answers our follow-up without repeating the price ("This is price each, New condition, with
-- 8130-3, quote valid for 30 days"). Such a reply now completes the supplier's latest offer on that RFQ: each term it
-- states fills the offer and clears its flag, and the reply gets its own follow-up for whatever is still open (039).
-- The reader also passes how long a quote is valid (valid_days), on new offers and clarifications alike.
-- Same as 036 otherwise.
CREATE OR REPLACE FUNCTION aviation.record_supplier_reply_reading(target_gmail text, thread text, sender text, reply jsonb, failure text)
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
    earlier supplier_quotes%ROWTYPE;
    valid timestamptz := CASE WHEN reply->>'valid_days' ~ '^\d{1,3}$' AND (reply->>'valid_days')::integer > 0
        -- shortcut: counted from reading, minutes after the mail arrived; use the mail date if validity ever gets tight.
        THEN now() + make_interval(days => (reply->>'valid_days')::integer) END;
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
    offered := ARRAY(SELECT upper(btrim(x)) FROM jsonb_array_elements_text(coalesce(reply->'certificates', '[]')) x
                     WHERE btrim(x) <> '');
    IF target_rfq IS NOT NULL AND reply->>'outcome' IS DISTINCT FROM 'declined'
       AND reply->>'price' !~ '^\d{1,12}(\.\d{1,4})?$' IS NOT FALSE THEN
        SELECT * INTO earlier FROM supplier_quotes WHERE rfq_id = target_rfq ORDER BY id DESC LIMIT 1 FOR UPDATE;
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
                'moq', CASE WHEN reply->>'moq' ~ whole AND (reply->>'moq')::integer > 0 THEN reply->>'moq' END, 'valid_until', valid,
                'confidence', CASE WHEN cardinality(reasons) = 0 THEN '1' ELSE '0' END, 'review_reasons', to_jsonb(reasons))) q;
        IF new_quote IS NULL THEN
            result := 'not_eligible'; remark := 'quote could not be recorded';
        ELSE
            UPDATE supplier_quotes SET supplier_note = remark,
                lead_time_days = CASE WHEN reply->>'lead_time_days' ~ whole THEN (reply->>'lead_time_days')::integer END
            WHERE id = new_quote;
            result := CASE WHEN flagged THEN 'quote_needs_review' ELSE 'quote' END;
        END IF;
    ELSIF earlier.id IS NOT NULL AND (reply->>'price_basis' IN ('each', 'total') OR reply->>'currency' ~ '^[A-Z]{3}$'
          OR reply->>'condition' ~ '^(NE|NS|OH|SV|AR)$' OR cardinality(offered) > 0 OR reply->>'quantity_available' ~ whole
          OR reply->>'lead_time_days' ~ whole OR valid IS NOT NULL) THEN
        -- A clarification: start from the offer's flags and settle each one the reply answers.
        reasons := earlier.review_reasons;
        IF reply->>'price_basis' IN ('each', 'total') THEN
            reasons := array_remove(reasons, 'price_basis');
            IF reply->>'price_basis' = 'total' THEN earlier.price := round(earlier.price / wanted.qty, 4); END IF;
        END IF;
        IF reply->>'currency' ~ '^[A-Z]{3}$' THEN
            earlier.currency := reply->>'currency'; reasons := array_remove(reasons, 'currency');
        END IF;
        IF reply->>'condition' ~ '^(NE|NS|OH|SV|AR)$' THEN
            earlier.condition := reply->>'condition';
            reasons := array_remove(array_remove(reasons, 'condition'), 'condition_not_accepted');
            IF earlier.condition <> upper(wanted.condition) AND NOT earlier.condition = ANY (wanted.alternate_conditions) THEN
                reasons := array_append(reasons, 'condition_not_accepted');
            END IF;
        END IF;
        IF cardinality(offered) > 0 THEN
            earlier.certs_offered := offered;
            reasons := array_remove(array_remove(reasons, 'certificates'), 'certificates_missing');
            IF EXISTS (SELECT FROM unnest(wanted.certs_required) c
                       WHERE NOT EXISTS (SELECT FROM unnest(offered) o WHERE position(upper(c) IN o) > 0)) THEN
                reasons := array_append(reasons, 'certificates_missing');
            END IF;
        END IF;
        IF reply->>'quantity_available' ~ whole THEN
            reasons := array_remove(reasons, 'quantity');
            IF (reply->>'quantity_available')::integer < wanted.qty THEN reasons := array_append(reasons, 'quantity'); END IF;
        END IF;
        -- The latest message replaces the earlier note; an answered question no longer holds the offer.
        reasons := array_remove(reasons, 'supplier_note');
        IF remark IS NOT NULL THEN reasons := array_append(reasons, 'supplier_note'); END IF;

        UPDATE supplier_quotes SET price = earlier.price, currency = earlier.currency, condition = earlier.condition,
            certs_offered = earlier.certs_offered, review_reasons = reasons, supplier_note = remark,
            confidence = CASE WHEN cardinality(reasons) = 0 THEN 1 ELSE 0 END,
            lead_time_days = CASE WHEN reply->>'lead_time_days' ~ whole THEN (reply->>'lead_time_days')::integer ELSE lead_time_days END,
            valid_until = coalesce(valid, valid_until)
        WHERE id = earlier.id;
        IF cardinality(reasons) = 0 THEN
            UPDATE deals SET status = 'quotes_received' WHERE id = review.deal_id AND status = 'rfq_sent';
            UPDATE rfqs SET status = 'quoted' WHERE id = target_rfq AND status = 'sent';
        END IF;
        new_quote := earlier.id;
        result := CASE WHEN cardinality(reasons) > 0 THEN 'quote_needs_review' ELSE 'quote' END;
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
        jsonb_build_object('outcome', result, 'quote_id', new_quote, 'review_reasons', reasons, 'note', left(remark, 300),
            'clarified', earlier.id IS NOT NULL AND new_quote = earlier.id));
    RETURN result;
END
$$;
