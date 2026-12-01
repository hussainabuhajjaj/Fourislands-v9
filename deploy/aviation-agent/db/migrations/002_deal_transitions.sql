CREATE FUNCTION aviation.deal_transition_allowed(previous aviation.deal_status, next aviation.deal_status)
RETURNS boolean LANGUAGE sql IMMUTABLE STRICT
SET search_path = pg_catalog, aviation
AS $$
    SELECT CASE previous
        WHEN 'new' THEN next IN ('needs_review', 'sourcing', 'lost', 'cancelled')
        WHEN 'needs_review' THEN next IN ('sourcing', 'lost', 'cancelled')
        WHEN 'sourcing' THEN next IN ('needs_review', 'rfq_sent', 'lost', 'cancelled')
        WHEN 'rfq_sent' THEN next IN ('needs_review', 'quotes_received', 'lost', 'cancelled')
        WHEN 'quotes_received' THEN next IN ('needs_review', 'quoted', 'lost', 'cancelled')
        WHEN 'quoted' THEN next IN ('needs_review', 'po_received', 'lost', 'cancelled')
        WHEN 'po_received' THEN next IN ('shipping', 'cancelled')
        WHEN 'shipping' THEN next IN ('delivered', 'cancelled')
        ELSE false
    END
$$;

CREATE FUNCTION aviation.enforce_deal_transition()
RETURNS trigger LANGUAGE plpgsql
SET search_path = pg_catalog, aviation
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.status NOT IN ('new', 'needs_review') THEN
            RAISE EXCEPTION 'Invalid initial deal status: %', NEW.status USING ERRCODE = '23514';
        END IF;
    ELSIF NEW.status IS DISTINCT FROM OLD.status AND
        NOT deal_transition_allowed(OLD.status, NEW.status) THEN
        RAISE EXCEPTION 'Invalid deal transition: % -> %', OLD.status, NEW.status USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END
$$;

CREATE TRIGGER enforce_deal_transition
BEFORE INSERT OR UPDATE ON aviation.deals
FOR EACH ROW EXECUTE FUNCTION aviation.enforce_deal_transition();
