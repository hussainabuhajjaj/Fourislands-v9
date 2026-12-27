-- The website prices offers by calling quote_margin_input as aviation_quote, which has no table rights. The function
-- ran with the caller's rights since 007, so every automatic buyer quote failed with "permission denied for table
-- deals" (deal 16, offer 5, 20 December 2026). Like the website's other functions, it now runs with the owner's
-- rights; it only reads, its search_path is fixed and PUBLIC cannot run it (007).
ALTER FUNCTION aviation.quote_margin_input(bigint, bigint, text, integer, bigint) SECURITY DEFINER;

-- Offers that failed only because of this are tried once more by the agent.
UPDATE aviation.supplier_quotes SET auto_quote_result = NULL, auto_quote_claimed_at = NULL
WHERE auto_quote_result LIKE 'failed: 500%' AND auto_quote_result LIKE '%Server Error%'
  AND NOT EXISTS (SELECT FROM aviation.customer_quotes cq JOIN aviation.rfqs r ON r.deal_id = cq.deal_id
                  WHERE r.id = supplier_quotes.rfq_id);
