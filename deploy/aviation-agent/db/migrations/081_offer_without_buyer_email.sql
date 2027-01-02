-- Deal 697 (30 December 2026): without the buyer's email the board said "the agent is already sourcing" while a supplier's
-- offer was already held for the buyer's answer. The board now names the newest open offer in that step.
DO $migration$
DECLARE
    fn constant regprocedure := 'aviation.panel_agent_board()';
    old constant text := '''the agent is already sourcing''';
    def text := pg_get_functiondef(fn);
BEGIN
    IF array_length(string_to_array(def, old), 1) <> 2 THEN
        RAISE EXCEPTION '081: % does not contain % exactly once', fn, old;
    END IF;
    EXECUTE replace(def, old,
        '(SELECT s.company || '' sent an offer on RFQ '' || r.id || coalesce('' in condition '' || upper(o.condition), '''')
                     FROM rfqs r JOIN supplier_quotes o ON o.rfq_id = r.id JOIN contacts s ON s.id = r.supplier_id
                     WHERE r.deal_id = d.id AND r.status IN (''sent'', ''quoted'') AND o.price IS NOT NULL
                       AND (o.valid_until IS NULL OR o.valid_until > now())
                     ORDER BY o.id DESC LIMIT 1),
                    ' || old);
END
$migration$;
