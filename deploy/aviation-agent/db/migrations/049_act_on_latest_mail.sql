-- The agents read every deal email and act on each party's latest one (decided 9 December 2026):
-- 1. Mail keeps Gmail's receipt time; each reader takes a deal's (a supplier thread's) mail oldest first, one per run,
--    so the newest message is always acted on last.
-- 2. Buyer or supplier mail that no agent acts on at the deal's stage, and supplier mail from a sender without an open
--    RFQ, is flagged for the operator (agent board and agent report) instead of being skipped silently.
-- 3. A supplier saying its price is final is recorded as final_offer: no follow-up asks for a better price again, and the
--    offer stands or is rejected against the buyer's target (047).
ALTER TABLE aviation.email_messages ADD COLUMN received_at timestamptz NOT NULL DEFAULT now();
ALTER TABLE aviation.supplier_reply_reviews DROP CONSTRAINT supplier_reply_reviews_outcome_check,
    ADD CONSTRAINT supplier_reply_reviews_outcome_check CHECK (outcome IN
        ('claimed', 'quote', 'quote_needs_review', 'final_offer', 'declined', 'needs_review', 'failed', 'not_eligible'));

-- Each function keeps its live body with only these changes; every edit must match exactly once.
DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.link_mailbox_message(text,text,text,text)',
         'link_mailbox_message(message_id text, thread text, sender text, subject text)',
         'link_mailbox_message(message_id text, thread text, sender text, subject text, received timestamptz)'],
        ['aviation.link_mailbox_message(text,text,text,text)', '
    sender_company text;
', '
    sender_company text;
    unread boolean := false;
'],
        ['aviation.link_mailbox_message(text,text,text,text)', 'WHERE d.id = found_deal;
', 'WHERE d.id = found_deal;
        -- Mail that no reader takes at this stage goes to the operator (049); the readers'' claims use the same stages.
        unread := NOT EXISTS (SELECT FROM deals d WHERE d.id = found_deal AND CASE found_kind
            WHEN ''buyer'' THEN d.status IN (''new'', ''sourcing'', ''rfq_sent'', ''quotes_received'')
                OR (d.status = ''quoted'' AND EXISTS (SELECT FROM customer_quotes q WHERE q.deal_id = d.id AND q.status = ''sent''))
            -- Before the RFQ goes out the deal still reaches rfq_sent, where the reader takes it.
            WHEN ''supplier'' THEN d.status IN (''new'', ''sourcing'', ''rfq_sent'', ''quotes_received'')
            ELSE false END);
        flagged := flagged OR unread;
'],
        ['aviation.link_mailbox_message(text,text,text,text)', 'INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed)
    VALUES (message_id, thread, found_kind || ''_mail'', found_deal, true)',
         'INSERT INTO email_messages (gmail_id, thread_id, category, deal_id, processed, received_at)
    VALUES (message_id, thread, found_kind || ''_mail'', found_deal, true, least(coalesce(received, now()), now()))'],
        ['aviation.link_mailbox_message(text,text,text,text)', 'jsonb_build_object(''kind'', found_kind)',
         'jsonb_build_object(''kind'', found_kind, ''note'', CASE WHEN unread
                THEN ''no agent acts on '' || found_kind || '' mail at this stage: '' || left(subject, 150) END)'],

        ['aviation.claim_buyer_replies(integer)', 'SELECT m.gmail_id, m.deal_id FROM email_messages m',
         'SELECT DISTINCT ON (m.deal_id) m.gmail_id, m.deal_id FROM email_messages m'],
        ['aviation.claim_buyer_replies(integer)', 'ORDER BY m.gmail_id LIMIT', 'ORDER BY m.deal_id, m.received_at, m.gmail_id LIMIT'],
        ['aviation.claim_buyer_context(integer)', 'SELECT m.gmail_id, m.deal_id FROM email_messages m',
         'SELECT DISTINCT ON (m.deal_id) m.gmail_id, m.deal_id FROM email_messages m'],
        ['aviation.claim_buyer_context(integer)', 'ORDER BY m.gmail_id LIMIT', 'ORDER BY m.deal_id, m.received_at, m.gmail_id LIMIT'],
        ['aviation.claim_supplier_replies(integer)', 'SELECT m.gmail_id, m.deal_id FROM email_messages m',
         'SELECT DISTINCT ON (m.thread_id) m.gmail_id, m.deal_id FROM email_messages m'],
        ['aviation.claim_supplier_replies(integer)', 'ORDER BY m.gmail_id LIMIT', 'ORDER BY m.thread_id, m.received_at, m.gmail_id LIMIT'],

        ['aviation.record_supplier_reply_reading(text,text,text,jsonb,text)', 'ELSIF reply->>''outcome'' = ''quote'' AND',
         'ELSIF reply->>''outcome'' IN (''quote'', ''final_offer'') AND'],
        ['aviation.record_supplier_reply_reading(text,text,text,jsonb,text)', '-- a question, an acknowledgement, or a price without its number
    END IF;
', '-- a question, an acknowledgement, or a price without its number
    END IF;
    -- "Our price is final" (049): the latest offer stands, no follow-up asks for a better price, 047 keeps or rejects it.
    -- An offer with terms still open keeps quote_needs_review, so its follow-up still asks for them.
    IF reply->>''outcome'' = ''final_offer'' AND result IN (''quote'', ''needs_review'') AND coalesce(new_quote, earlier.id) IS NOT NULL THEN
        result := ''final_offer''; new_quote := coalesce(new_quote, earlier.id);
    END IF;
'],
        ['aviation.record_supplier_reply_reading(text,text,text,jsonb,text)', 'CASE WHEN result IN (''quote'', ''declined'') THEN',
         'CASE WHEN result IN (''quote'', ''declined'', ''final_offer'') THEN'],
        -- A reply from a sender without an open RFQ now reaches the operator.
        ['aviation.record_supplier_reply_reading(text,text,text,jsonb,text)', '
             WHEN result = ''not_eligible'' THEN ''supplier_reply_skipped''', '']
    ];
    i integer;
    fn regprocedure;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        IF fn IS DISTINCT FROM edits[i][1]::regprocedure THEN
            fn := edits[i][1]::regprocedure;
            def := pg_get_functiondef(fn);
        END IF;
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '049: % does not contain % exactly once', fn, edits[i][2];
        END IF;
        def := replace(def, edits[i][2], edits[i][3]);
        IF i = array_length(edits, 1) OR edits[i + 1][1]::regprocedure <> fn THEN
            EXECUTE def;
        END IF;
    END LOOP;
END
$migration$;

-- The edited body was created under the new five-argument signature; the old one now only passes on without a time,
-- so its grants (029, 031) and callers keep working.
CREATE OR REPLACE FUNCTION aviation.link_mailbox_message(message_id text, thread text, sender text, subject text)
RETURNS TABLE (deal_id bigint, kind text, needs_review boolean)
LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$ SELECT * FROM aviation.link_mailbox_message(message_id, thread, sender, subject, NULL::timestamptz) $$;

REVOKE ALL ON FUNCTION aviation.link_mailbox_message(text, text, text, text, timestamptz) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_sourcing') THEN
        GRANT EXECUTE ON FUNCTION aviation.link_mailbox_message(text, text, text, text, timestamptz) TO aviation_sourcing;
    END IF;
    -- The n8n agents log in as aviation_intake (see 031).
    IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_intake') THEN
        GRANT EXECUTE ON FUNCTION aviation.link_mailbox_message(text, text, text, text, timestamptz) TO aviation_intake;
    END IF;
END
$$;
