-- The agent searched a deal for suppliers only if nobody ever had, so one manual search ended automatic sourcing
-- (deals 12 and 20), and a deal whose search found nobody waited for the operator as a "flagged message" without any
-- message (deals 19 and 27). One rule now says when the agent searches again; the finder and the board both use it.
-- At most 2 agent searches per deal, as in 047. NULL: the agent will not search by itself.
CREATE FUNCTION aviation.next_supplier_search(target_deal bigint, quiet_days integer)
RETURNS timestamptz
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    SELECT coalesce(greatest(
            (SELECT max(coalesce(s.finished_at, s.created_at)) FROM supplier_searches s WHERE s.deal_id = d.id),
            (SELECT max(r.sent_at) FROM rfqs r WHERE r.deal_id = d.id AND r.status NOT IN ('no_bid', 'out_of_stock')))
        + make_interval(days => greatest(quiet_days, 1)), now())
    FROM deals d
    WHERE d.id = target_deal AND d.condition IN ('NE', 'NS', 'OH', 'SV', 'AR')
      AND NOT EXISTS (SELECT FROM supplier_searches s WHERE s.deal_id = d.id AND s.status IN ('queued', 'claimed'))
      AND (SELECT count(*) FROM supplier_searches s WHERE s.deal_id = d.id AND s.requested_by = 'agent:supplier_finder') < 2
      AND ((d.status = 'rfq_sent'
            AND EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id AND r.sent_at IS NOT NULL)
            AND NOT EXISTS (SELECT FROM rfqs r JOIN supplier_quotes q ON q.rfq_id = r.id WHERE r.deal_id = d.id))
        -- Before any supplier is known, the agent only repeats a search that was asked for and found nobody.
        OR (d.status IN ('needs_review', 'sourcing')
            AND EXISTS (SELECT FROM supplier_searches s WHERE s.deal_id = d.id)
            AND NOT EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id)
            AND NOT EXISTS (SELECT FROM deal_supplier_listings l WHERE l.deal_id = d.id)));
$$;

DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.claim_supplier_searches(integer,integer)', 'WHERE d.status = ''rfq_sent'' AND d.condition IN (''NE'', ''NS'', ''OH'', ''SV'', ''AR'')
      AND NOT EXISTS (SELECT FROM supplier_searches s WHERE s.deal_id = d.id)
      AND NOT EXISTS (SELECT FROM rfqs r JOIN supplier_quotes q ON q.rfq_id = r.id WHERE r.deal_id = d.id)
      AND EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id AND r.sent_at IS NOT NULL)
      AND NOT EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id AND r.sent_at IS NOT NULL
          AND r.status NOT IN (''no_bid'', ''out_of_stock'')
          AND r.sent_at > now() - make_interval(days => greatest(quiet_days, 1)))',
         'WHERE d.status IN (''needs_review'', ''sourcing'', ''rfq_sent'') AND aviation.next_supplier_search(d.id, quiet_days) <= now()'],
        -- An empty search is not a message to check, and must not hide one.
        ['aviation.panel_agent_board()', '''message_sent'', ''supplier_no_answer'')', '''message_sent'', ''supplier_no_answer'', ''supplier_search_needs_review'')'],
        ['aviation.panel_agent_board()', 'WHEN d.status = ''rfq_sent''
                AND EXISTS (SELECT FROM audit_log l WHERE l.deal_id = d.id AND l.action = ''supplier_no_answer'')
                AND NOT EXISTS (SELECT FROM supplier_searches x WHERE x.deal_id = d.id AND x.status IN (''queued'', ''claimed''))
',
         'WHEN d.status IN (''needs_review'', ''sourcing'', ''rfq_sent'')
                AND EXISTS (SELECT FROM supplier_searches x WHERE x.deal_id = d.id AND x.status IN (''queued'', ''claimed''))
                THEN ''Agent: searching for suppliers''
            WHEN d.status IN (''needs_review'', ''sourcing'')
                AND EXISTS (SELECT FROM supplier_searches x WHERE x.deal_id = d.id)
                AND NOT EXISTS (SELECT FROM rfqs r WHERE r.deal_id = d.id)
                AND NOT EXISTS (SELECT FROM deal_supplier_listings l WHERE l.deal_id = d.id)
                THEN coalesce(''Agent: found no supplier; searching again on '' || to_char(aviation.next_supplier_search(d.id, 3), ''FMDD Mon''),
                    ''You: the agent found no supplier; add one or close the deal'')
            WHEN d.status = ''rfq_sent''
'],
        ['aviation.panel_agent_board()', 'THEN ''You: no supplier answered; add another supplier or close the deal''',
         'THEN coalesce(''Agent: no supplier left to wait for; searching for others on '' || to_char(aviation.next_supplier_search(d.id, 3), ''FMDD Mon''),
                    ''You: no supplier left to wait for; add another supplier or close the deal'')']
    ];
    i integer;
    def text;
BEGIN
    FOR i IN 1 .. array_length(edits, 1) LOOP
        def := pg_get_functiondef(edits[i][1]::regprocedure);
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '064: % does not contain % exactly once', edits[i][1], edits[i][2];
        END IF;
        EXECUTE replace(def, edits[i][2], edits[i][3]);
    END LOOP;
END
$migration$;

REVOKE ALL ON FUNCTION aviation.next_supplier_search(bigint, integer) FROM PUBLIC;
