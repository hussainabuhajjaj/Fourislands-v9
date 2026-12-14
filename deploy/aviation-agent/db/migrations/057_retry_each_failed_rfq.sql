-- 055/056 treated a newer approval of the same kind as replacing an older failed one. Each supplier RFQ is its own
-- email (deal 16 has one per supplier), so a failed RFQ stays open while its RFQ still points at the failed draft and
-- is unsent. The board's "could not be sent" step now uses the same list as the deal page.
CREATE OR REPLACE FUNCTION aviation.panel_failed_sends(target_deal bigint)
RETURNS TABLE (id bigint, label text, error text, failed_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT a.id,
        CASE WHEN a.message_type = 'supplier_rfq' AND c.company IS NOT NULL THEN 'Supplier RFQ · ' || c.company
             ELSE initcap(replace(a.message_type, '_', ' ')) END,
        a.send_error, a.send_claimed_at
    FROM approvals a
    JOIN deals d ON d.id = a.deal_id AND d.status NOT IN ('delivered', 'lost', 'cancelled')
    LEFT JOIN rfqs r ON r.gmail_draft_id = a.gmail_draft_id
    LEFT JOIN contacts c ON c.id = r.supplier_id
    WHERE a.deal_id = target_deal AND a.send_error IS NOT NULL
      AND CASE WHEN a.message_type = 'supplier_rfq' THEN r.sent_at IS NULL AND r.id IS NOT NULL
               ELSE NOT EXISTS (SELECT FROM approvals g WHERE g.deal_id = a.deal_id AND g.message_type = a.message_type AND g.id > a.id) END
    ORDER BY a.id;
$$;

DO $migration$
DECLARE
    old constant text := 'WHEN EXISTS (SELECT FROM approvals f WHERE f.deal_id = d.id AND f.send_error IS NOT NULL
                         AND NOT EXISTS (SELECT FROM approvals g WHERE g.deal_id = f.deal_id
                                         AND g.message_type = f.message_type AND g.id > f.id))';
    def text := pg_get_functiondef('aviation.panel_agent_board()'::regprocedure);
BEGIN
    IF array_length(string_to_array(def, old), 1) <> 2 THEN
        RAISE EXCEPTION '057: panel_agent_board does not contain the 055 step exactly once';
    END IF;
    EXECUTE replace(def, old, 'WHEN EXISTS (SELECT FROM aviation.panel_failed_sends(d.id))');
END
$migration$;
