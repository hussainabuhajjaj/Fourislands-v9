-- Buyer replies on quoted deals: the agent reads the buyer's stated offer and proposes a reply through
-- propose_negotiation. Each message is reviewed once; every new price still waits for operator approval.
CREATE TABLE aviation.buyer_reply_reviews (
    gmail_id text PRIMARY KEY REFERENCES aviation.email_messages,
    deal_id bigint NOT NULL REFERENCES aviation.deals,
    outcome text NOT NULL DEFAULT 'claimed'
        CHECK (outcome IN ('claimed', 'failed', 'no_offer', 'currency_mismatch', 'not_eligible', 'accept', 'counter', 'refer')),
    round_id bigint REFERENCES aviation.negotiation_rounds,
    note text CHECK (length(note) <= 300),
    claimed_at timestamptz NOT NULL DEFAULT now(),
    reviewed_at timestamptz
);

-- Buyer mail linked by the mailbox agent to a quoted deal with a sent quote, claimed once, only in draft or send mode.
CREATE FUNCTION aviation.claim_buyer_replies(batch integer)
RETURNS TABLE (gmail_id text, deal_id bigint, currency text, quoted_price text)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH claimed AS (
        INSERT INTO buyer_reply_reviews (gmail_id, deal_id)
        SELECT m.gmail_id, m.deal_id FROM email_messages m JOIN deals d ON d.id = m.deal_id
        WHERE m.category = 'buyer_mail' AND d.status = 'quoted'
          AND (SELECT c.mode FROM aviation.agent_control() c) IN ('draft', 'send')
          AND EXISTS (SELECT FROM customer_quotes q WHERE q.deal_id = d.id AND q.status = 'sent')
          AND NOT EXISTS (SELECT FROM buyer_reply_reviews r WHERE r.gmail_id = m.gmail_id)
        ORDER BY m.gmail_id LIMIT least(greatest(batch, 1), 10)
        ON CONFLICT DO NOTHING
        RETURNING buyer_reply_reviews.gmail_id, buyer_reply_reviews.deal_id
    )
    SELECT c.gmail_id, c.deal_id, q.currency, q.price::text FROM claimed c
    JOIN LATERAL (SELECT x.currency, x.price FROM customer_quotes x
                  WHERE x.deal_id = c.deal_id AND x.status = 'sent' ORDER BY x.version DESC LIMIT 1) q ON true;
$$;

-- offer is the buyer's stated total as written (digits and an optional decimal point), or NULL when there is none.
CREATE FUNCTION aviation.record_buyer_reply(target_gmail text, offer text, offer_currency text, failure text)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE
    review buyer_reply_reviews%ROWTYPE;
    base customer_quotes%ROWTYPE;
    rec negotiation_rounds%ROWTYPE;
    result text;
BEGIN
    SELECT * INTO review FROM buyer_reply_reviews WHERE gmail_id = target_gmail AND outcome = 'claimed' FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT * INTO base FROM customer_quotes
    WHERE deal_id = review.deal_id AND status = 'sent' ORDER BY version DESC LIMIT 1;

    IF failure IS NOT NULL THEN
        result := 'failed';
    ELSIF offer IS NULL THEN
        result := 'no_offer';
    ELSIF offer !~ '^\d{1,14}(\.\d{1,4})?$' THEN
        result := 'failed'; failure := 'unreadable offer';
    ELSIF base.id IS NULL THEN
        result := 'not_eligible';
    ELSIF upper(btrim(coalesce(offer_currency, base.currency))) <> base.currency THEN
        result := 'currency_mismatch';  -- converting the buyer's currency is the operator's call
    ELSE
        rec := aviation.propose_negotiation(review.deal_id, base.id, offer::numeric, 'agent:negotiation');
        result := coalesce(rec.decision, 'not_eligible');
    END IF;

    UPDATE buyer_reply_reviews SET outcome = result, round_id = rec.id, note = left(failure, 300), reviewed_at = now()
    WHERE gmail_id = target_gmail;
    INSERT INTO audit_log (deal_id, actor, action, input, output)
    VALUES (review.deal_id, 'agent:negotiation',
        CASE WHEN result IN ('accept', 'counter') THEN 'buyer_reply_proposed' ELSE 'buyer_reply_needs_review' END,
        jsonb_build_object('gmail_id', target_gmail, 'offer', offer, 'currency', offer_currency),
        jsonb_build_object('outcome', result, 'round_id', rec.id, 'proposed_price', rec.proposed_price, 'note', left(failure, 300)));
    RETURN result;
END
$$;

REVOKE ALL ON FUNCTION aviation.claim_buyer_replies(integer), aviation.record_buyer_reply(text, text, text, text) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_sourcing') THEN
        GRANT EXECUTE ON FUNCTION aviation.claim_buyer_replies(integer), aviation.record_buyer_reply(text, text, text, text)
            TO aviation_sourcing;
    END IF;
END
$$;
