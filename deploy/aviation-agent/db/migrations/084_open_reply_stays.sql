-- Deal 28 (1 January 2027): Total Aviation asked us to make an offer. After 3 days the board dropped the open reply (080)
-- and its RFQ was recorded as "no price" (063), so the board only said the agent was searching for others. A reply that asks
-- us something (it has a note) on an RFQ without an offer now stays until a newer reply, a drafted answer or a closed RFQ
-- ("Seller declined"). Replies without a question, and replies on an RFQ with an offer, still end after 3 days.
-- shortcut: an answer sent by hand from Gmail is not noticed, upgrade when the mailbox agent links our own sent replies.
DO $migration$
DECLARE
    fn constant regprocedure := 'aviation.panel_agent_board()';
    old constant text := 'AND v.reviewed_at > now() - interval ''3 days'' AND NOT aviation.rfq_unanswered(r.id)';
    def text := pg_get_functiondef(fn);
BEGIN
    IF array_length(string_to_array(def, old), 1) <> 2 THEN
        RAISE EXCEPTION '084: % does not contain % exactly once', fn, old;
    END IF;
    EXECUTE replace(def, old, 'AND (v.reviewed_at > now() - interval ''3 days'' AND NOT aviation.rfq_unanswered(r.id)
            OR v.outcome = ''needs_review'' AND v.note IS NOT NULL AND NOT EXISTS (SELECT FROM supplier_quotes o WHERE o.rfq_id = r.id))');
END
$migration$;
