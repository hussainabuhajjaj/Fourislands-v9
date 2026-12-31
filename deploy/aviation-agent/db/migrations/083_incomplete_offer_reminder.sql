-- Deal 16 (31 December 2026): Airplane Parts Direct offered the wanted condition, was asked once for the price basis and
-- certificates, and was never reminded: 063 only chases RFQs without any reply. An incomplete offer now gets one reminder
-- in the same thread, 3 days after our questions left, through the follow-up step that asked them.
-- shortcut: an answer the mailbox did not link to the deal is not noticed, the supplier is then reminded once anyway.
ALTER TABLE aviation.supplier_reply_reviews ADD COLUMN follow_up_reminded_at timestamptz;

CREATE FUNCTION aviation.follow_up_reminder_due(target_gmail text)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT EXISTS (SELECT FROM supplier_reply_reviews v JOIN supplier_quotes q ON q.id = v.quote_id
        JOIN rfqs r ON r.id = q.rfq_id
        JOIN approvals f ON f.gmail_draft_id = v.follow_up_draft_id AND f.message_type = 'supplier_follow_up'
        WHERE v.gmail_id = target_gmail AND v.outcome = 'quote_needs_review' AND v.follow_up_reminded_at IS NULL
          AND f.sent_at <= now() - interval '3 days'
          AND (q.valid_until IS NULL OR q.valid_until > now())
          -- Something the supplier can complete; a refused condition or a possible repair is not.
          AND q.review_reasons && ARRAY['price_basis', 'currency', 'condition', 'certificates', 'certificates_missing', 'quantity']
          AND q.supplier_note LIKE 'May be a repair or exchange offer%' IS NOT TRUE
          AND NOT ('condition_not_accepted' = ANY (q.review_reasons) AND EXISTS (SELECT FROM buyer_condition_questions b
              WHERE b.deal_id = r.deal_id AND b.answer = 'no' AND upper(q.condition) = ANY (b.conditions)))
          -- Nothing newer from this supplier, read or not.
          AND NOT EXISTS (SELECT FROM email_messages m LEFT JOIN supplier_reply_reviews n ON n.gmail_id = m.gmail_id
              WHERE m.deal_id = r.deal_id AND m.category = 'supplier_mail' AND m.gmail_id <> v.gmail_id
                AND coalesce(n.claimed_at, now()) >= v.claimed_at
                AND (n.rfq_id = r.id OR n.rfq_id IS NULL AND n.outcome IS DISTINCT FROM 'not_eligible')));
$$;

REVOKE ALL ON FUNCTION aviation.follow_up_reminder_due(text) FROM PUBLIC;

DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.claim_supplier_follow_ups(integer)', 'WHERE x.follow_up_draft_id IS NULL',
         'WHERE (x.follow_up_draft_id IS NULL OR aviation.follow_up_reminder_due(x.gmail_id))'],
        ['aviation.claim_supplier_follow_ups(integer)', 'RETURNING v.gmail_id, v.deal_id, v.quote_id',
         'RETURNING v.gmail_id, v.deal_id, v.quote_id, v.follow_up_draft_id'],
        ['aviation.claim_supplier_follow_ups(integer)', 'ELSE aviation.supplier_follow_up_body(c.gmail_id) END',
         'WHEN c.follow_up_draft_id IS NOT NULL THEN replace(aviation.supplier_follow_up_body(c.gmail_id),
            ''Thank you for your quote for part number'', ''This is a short reminder about your quote for part number'')
        ELSE aviation.supplier_follow_up_body(c.gmail_id) END'],
        ['aviation.record_supplier_follow_up_draft(text,text)', 'SET follow_up_draft_id = draft_id',
         'SET follow_up_draft_id = draft_id,
        follow_up_reminded_at = CASE WHEN follow_up_draft_id IS NOT NULL THEN now() END'],
        ['aviation.record_supplier_follow_up_draft(text,text)', 'AND follow_up_draft_id IS NULL',
         'AND (follow_up_draft_id IS NULL OR aviation.follow_up_reminder_due(gmail_id))']
    ];
    i integer;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '083: % does not contain % exactly once', edits[i][1], edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;
