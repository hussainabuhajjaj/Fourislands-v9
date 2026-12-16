BEGIN;
SET LOCAL search_path = aviation, pg_catalog;

DO $$
DECLARE
    digest constant jsonb := jsonb_build_object('category', 'needs_review', 'confidence', 0, 'language', 'en', 'aog', false,
        'marketplace', 'stockmarket', 'parts', jsonb_build_array(
            jsonb_build_object('part_number', '204-012-104-005', 'quantity', 4, 'condition', 'NE', 'buyer_company', 'PT. FERO NUSA PERKASA'),
            jsonb_build_object('part_number', 'GE90-94B', 'quantity', null, 'condition', 'NE', 'buyer_company', 'SONOVISION'),
            jsonb_build_object('part_number', 'X-1', 'quantity', 2, 'condition', 'MFG, CERT', 'buyer_company', 'SONOVISION'),
            jsonb_build_object('part_number', '2474M64P07', 'quantity', 2, 'condition', 'NE, AR', 'buyer_company', 'SKYWARDS GLOBAL')));
    result jsonb;
    deal_ids bigint[];
    fero bigint;
BEGIN
    result := aviation.record_intake('gmail', 'sm-1', 't-sm-1', 'notice@stockmarket.aero', digest);
    deal_ids := ARRAY(SELECT jsonb_array_elements_text(result->'deal_ids')::bigint);
    ASSERT cardinality(deal_ids) = 2, 'only lines with a part, quantity, condition and company become deals';
    SELECT id INTO STRICT fero FROM deals WHERE source = 'stockmarket.aero' AND source_request_id = 'PT. FERO NUSA PERKASA';
    ASSERT (SELECT status = 'sourcing' AND qty = 4 AND condition = 'NE' FROM deals WHERE id = fero);
    ASSERT (SELECT condition = 'NE' AND alternate_conditions = '{AR}' FROM deals WHERE source_request_id = 'SKYWARDS GLOBAL');
    ASSERT (SELECT c.email LIKE 'buyer-%@email-needed.invalid' AND c.company = 'PT. FERO NUSA PERKASA'
            FROM deals d JOIN contacts c ON c.id = d.buyer_id WHERE d.id = fero);
    ASSERT (SELECT count(*) FROM supplier_searches WHERE deal_id = ANY (deal_ids) AND status = 'queued') = 2, 'search starts at once';
    ASSERT (SELECT next_step LIKE 'You: add the buyer''s email%' FROM aviation.panel_agent_board() WHERE id = fero);

    -- A later digest with the same buyer and part adds nothing; mail not from StockMarket never creates deals.
    ASSERT aviation.record_intake('gmail', 'sm-2', 't-sm-2', 'notice@stockmarket.aero', digest)->'deal_ids' = '[]';
    ASSERT aviation.record_intake('gmail', 'sm-3', 't-sm-3', 'someone@example.test',
        jsonb_set(digest, '{parts,0,buyer_company}', '"Other Buyer"'))->'deal_ids' = '[]';

    -- The operator adds the real email; agents and bad addresses are refused.
    ASSERT aviation.set_deal_buyer_email(fero, 'buyer@fero.test', 'agent:x') IS NULL;
    ASSERT aviation.set_deal_buyer_email(fero, 'not-an-email', 'admin:1') IS NULL;
    ASSERT aviation.set_deal_buyer_email(fero, ' Buyer@Fero.test ', 'admin:1') = fero;
    ASSERT (SELECT c.email = 'buyer@fero.test' FROM deals d JOIN contacts c ON c.id = d.buyer_id WHERE d.id = fero);
    ASSERT aviation.set_deal_buyer_email(fero, 'other@fero.test', 'admin:1') IS NULL, 'only a placeholder is replaced';
    ASSERT (SELECT next_step IS DISTINCT FROM 'You: add the buyer''s email from StockMarket (the agent is already sourcing)'
            FROM aviation.panel_agent_board() WHERE id = fero);
    -- The known buyer takes the next request from the same company directly.
    ASSERT cardinality(aviation.record_stockmarket_digest('sm-4', jsonb_build_array(jsonb_build_object(
        'part_number', 'NEW-1', 'quantity', 1, 'condition', 'OH', 'buyer_company', 'pt. fero nusa perkasa')))) = 1;
    ASSERT (SELECT c.email = 'buyer@fero.test' FROM deals d JOIN parts p ON p.id = d.part_id JOIN contacts c ON c.id = d.buyer_id
            WHERE p.part_number = 'NEW1');
END
$$;
ROLLBACK;
\echo StockMarket digest deals verified.
