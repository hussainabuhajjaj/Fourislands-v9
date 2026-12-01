CREATE TABLE aviation.shipping_checklists (
    deal_id bigint PRIMARY KEY REFERENCES aviation.deals,
    ship_to text NOT NULL,
    incoterm text NOT NULL,
    carrier text NOT NULL,
    payment_status text NOT NULL,
    payment_reference text NOT NULL,
    approved_by text NOT NULL,
    approved_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE aviation.documents
    ADD COLUMN version integer CHECK (version > 0),
    ADD COLUMN document_reference text,
    ADD COLUMN certificate_part text,
    ADD COLUMN expires_on date,
    ADD COLUMN submitted_at timestamptz,
    ADD COLUMN submitted_by text,
    ADD COLUMN review_status text NOT NULL DEFAULT 'unreviewed' CHECK (review_status IN ('unreviewed','pending','approved','rejected')),
    ADD COLUMN reviewed_at timestamptz,
    ADD COLUMN reviewed_by text,
    ADD UNIQUE (deal_id,type,version);

CREATE FUNCTION aviation.panel_shipping_checklist(target_deal bigint)
RETURNS SETOF aviation.shipping_checklists
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$ SELECT * FROM shipping_checklists WHERE deal_id=target_deal $$;

CREATE FUNCTION aviation.save_shipping_checklist(target_deal bigint, fields jsonb, reviewer text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$'
        OR NOT coalesce(fields->>'incoterm' IN ('EXW','FCA','CPT','CIP','DAP','DPU','DDP','FAS','FOB','CFR','CIF'),false)
        OR NOT coalesce(fields->>'payment_status' IN ('cleared','approved_terms'),false)
        OR EXISTS (SELECT FROM unnest(ARRAY[fields->>'ship_to',fields->>'carrier',fields->>'payment_reference']) v
            WHERE NOT coalesce(length(btrim(v)) BETWEEN 1 AND 160,false)) THEN RETURN NULL; END IF;
    PERFORM FROM deals WHERE id=target_deal AND status='po_received' FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    INSERT INTO shipping_checklists AS c (deal_id,ship_to,incoterm,carrier,payment_status,payment_reference,approved_by)
    VALUES (target_deal,btrim(fields->>'ship_to'),fields->>'incoterm',btrim(fields->>'carrier'),
        fields->>'payment_status',btrim(fields->>'payment_reference'),reviewer)
    ON CONFLICT (deal_id) DO UPDATE SET ship_to=excluded.ship_to,incoterm=excluded.incoterm,carrier=excluded.carrier,
        payment_status=excluded.payment_status,payment_reference=excluded.payment_reference,
        approved_by=excluded.approved_by,approved_at=now()
    WHERE (c.ship_to,c.incoterm,c.carrier,c.payment_status,c.payment_reference,c.approved_by)
        IS DISTINCT FROM (excluded.ship_to,excluded.incoterm,excluded.carrier,excluded.payment_status,excluded.payment_reference,excluded.approved_by);
    IF FOUND THEN
        INSERT INTO audit_log(deal_id,actor,action,input) VALUES(target_deal,reviewer,'shipping_checklist_approved',fields);
    END IF;
    RETURN target_deal;
END
$$;

CREATE FUNCTION aviation.panel_shipping_documents(target_deal bigint)
RETURNS SETOF aviation.documents
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$ SELECT * FROM documents WHERE deal_id=target_deal ORDER BY type,version DESC NULLS LAST,id DESC $$;

CREATE FUNCTION aviation.submit_shipping_document(target_deal bigint, fields jsonb, reviewer text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE kind text := fields->>'type';
DECLARE reference text := nullif(btrim(fields->>'reference'),'');
DECLARE uri text := fields->>'file_link';
DECLARE part text := nullif(upper(regexp_replace(btrim(fields->>'certificate_part'),'[[:space:]‐‑–—-]','','g')),'');
DECLARE version_number integer := (fields->>'version')::integer;
DECLARE expiry date := (fields->>'expires_on')::date;
DECLARE existing documents%ROWTYPE;
DECLARE saved bigint;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$'
        OR NOT coalesce(kind IN ('8130-3','EASA Form 1','CoC','packing list','invoice'),false)
        OR NOT coalesce(version_number BETWEEN 1 AND 10000,false)
        OR NOT coalesce(length(reference) BETWEEN 1 AND 160,false)
        OR NOT coalesce(length(uri)<=2048 AND uri ~ '^https://[^[:space:]/]+/[^[:space:]]+$',false)
        OR (kind IN ('8130-3','EASA Form 1','CoC') AND NOT coalesce(part ~ '^[A-Z0-9][A-Z0-9./_]{0,79}$',false))
        THEN RETURN NULL; END IF;
    PERFORM FROM deals WHERE id=target_deal AND status='po_received' FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT * INTO existing FROM documents WHERE deal_id=target_deal AND type=kind AND version=version_number;
    IF FOUND THEN
        IF (existing.document_reference,existing.file_link,existing.certificate_part,existing.expires_on)
           IS NOT DISTINCT FROM (reference,uri,part,expiry) THEN RETURN existing.id; END IF;
        RETURN NULL;
    END IF;
    IF version_number <> (SELECT coalesce(max(version),0)+1 FROM documents WHERE deal_id=target_deal AND type=kind) THEN RETURN NULL; END IF;
    INSERT INTO documents(deal_id,type,file_link,version,document_reference,certificate_part,expires_on,submitted_at,submitted_by,review_status)
    VALUES(target_deal,kind,uri,version_number,reference,part,expiry,now(),reviewer,'pending')
    ON CONFLICT DO NOTHING RETURNING id INTO saved;
    IF saved IS NOT NULL THEN
        INSERT INTO audit_log(deal_id,actor,action,input) VALUES(target_deal,reviewer,'shipping_document_submitted',
            jsonb_build_object('document_id',saved,'type',kind,'version',version_number));
    END IF;
    RETURN saved;
END
$$;

CREATE FUNCTION aviation.review_shipping_document(target_deal bigint, target_document bigint, decision text, reviewer text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE candidate documents%ROWTYPE;
DECLARE expected_part text;
BEGIN
    IF reviewer IS NULL OR reviewer !~ '^admin:[1-9][0-9]*$' OR decision IS NULL
        OR decision NOT IN ('approved','rejected') THEN RETURN NULL; END IF;
    SELECT p.part_number INTO expected_part FROM deals d JOIN parts p ON p.id=d.part_id
    WHERE d.id=target_deal AND d.status='po_received' FOR UPDATE OF d;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT * INTO candidate FROM documents WHERE id=target_document AND deal_id=target_deal;
    IF NOT FOUND OR candidate.version IS NULL THEN RETURN NULL; END IF;
    IF candidate.review_status=decision THEN RETURN candidate.id; END IF;
    IF candidate.review_status<>'pending' OR (decision='approved' AND
        (candidate.expires_on < (now() AT TIME ZONE 'UTC')::date OR
        (candidate.type IN ('8130-3','EASA Form 1','CoC') AND candidate.certificate_part IS DISTINCT FROM expected_part)))
        THEN RETURN NULL; END IF;
    UPDATE documents SET review_status=decision,reviewed_at=now(),reviewed_by=reviewer WHERE id=target_document;
    INSERT INTO audit_log(deal_id,actor,action,input) VALUES(target_deal,reviewer,'shipping_document_reviewed',
        jsonb_build_object('document_id',target_document,'status',decision));
    RETURN target_document;
END
$$;

CREATE FUNCTION aviation.shipping_readiness(target_deal bigint)
RETURNS TABLE (issue text) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH deal AS (
        SELECT d.*,p.part_number FROM deals d JOIN parts p ON p.id=d.part_id WHERE d.id=target_deal
    ), required AS (
        SELECT 'packing list' AS kind UNION SELECT 'invoice'
        UNION SELECT CASE lower(regexp_replace(c,'[^a-zA-Z0-9]','','g'))
            WHEN '81303' THEN '8130-3'
            WHEN 'faa81303' THEN '8130-3' WHEN 'easaform1' THEN 'EASA Form 1'
            WHEN 'coc' THEN 'CoC' WHEN 'certificateofconformity' THEN 'CoC' ELSE btrim(c) END
        FROM deal CROSS JOIN LATERAL unnest(certs_required) c
    ), latest AS (
        SELECT DISTINCT ON (type) * FROM documents WHERE deal_id=target_deal AND version IS NOT NULL
        ORDER BY type,version DESC
    )
    SELECT 'Deal unavailable' WHERE NOT EXISTS (SELECT FROM deal)
    UNION ALL SELECT 'Approve ship-to, carrier, Incoterm and payment terms'
        WHERE NOT EXISTS (SELECT FROM shipping_checklists WHERE deal_id=target_deal)
    UNION ALL SELECT 'Verify the buyer PO and invoice and approve the supplier PO'
        WHERE NOT EXISTS (
            SELECT FROM buyer_purchase_orders b JOIN customer_quotes q ON q.id=b.customer_quote_id AND q.deal_id=b.deal_id
            JOIN supplier_purchases s ON s.buyer_purchase_order_id=b.id
            WHERE b.deal_id=target_deal AND b.invoice_ninja_invoice_id IS NOT NULL AND q.status='sent'
              AND q.export_approved_at IS NOT NULL AND s.approved_at IS NOT NULL AND s.invoice_ninja_purchase_order_id IS NOT NULL
        )
    UNION ALL SELECT required.kind || ': ' || CASE
        WHEN latest.id IS NULL THEN 'missing'
        WHEN latest.expires_on < (now() AT TIME ZONE 'UTC')::date THEN 'expired'
        WHEN latest.type IN ('8130-3','EASA Form 1','CoC') AND latest.certificate_part IS DISTINCT FROM deal.part_number THEN 'part mismatch'
        ELSE latest.review_status END
    FROM required CROSS JOIN deal LEFT JOIN latest ON latest.type=required.kind
    WHERE latest.id IS NULL OR latest.review_status<>'approved' OR latest.expires_on < (now() AT TIME ZONE 'UTC')::date
        OR (latest.type IN ('8130-3','EASA Form 1','CoC') AND latest.certificate_part IS DISTINCT FROM deal.part_number)
$$;

CREATE FUNCTION aviation.require_shipping_readiness()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
DECLARE evidence deal_fulfillment%ROWTYPE;
DECLARE shipment bigint;
BEGIN
    IF OLD.status IS NOT DISTINCT FROM NEW.status THEN RETURN NEW; END IF;
    IF NEW.status='shipping' THEN
        SELECT * INTO evidence FROM deal_fulfillment WHERE deal_id=NEW.id;
        IF evidence.acknowledgment IS NULL OR evidence.shipment_reference IS NULL
            OR EXISTS (SELECT FROM aviation.shipping_readiness(NEW.id))
            OR (evidence.certificate_reference IS NOT NULL AND NOT EXISTS (
                SELECT FROM documents x WHERE x.deal_id=NEW.id AND x.type IN ('8130-3','EASA Form 1','CoC')
                  AND x.document_reference=evidence.certificate_reference AND x.review_status='approved'
                  AND (x.expires_on IS NULL OR x.expires_on >= (now() AT TIME ZONE 'UTC')::date)
                  AND x.version=(SELECT max(v.version) FROM documents v WHERE v.deal_id=x.deal_id AND v.type=x.type)
            )) THEN
            RAISE EXCEPTION 'Shipping checklist or evidence incomplete' USING ERRCODE='23514', CONSTRAINT='aviation_shipping_readiness';
        END IF;
        INSERT INTO shipments(deal_id,carrier,tracking_number,ship_to,status)
        SELECT NEW.id,carrier,evidence.shipment_reference,ship_to,'in_transit' FROM shipping_checklists WHERE deal_id=NEW.id
        ON CONFLICT DO NOTHING RETURNING id INTO shipment;
        IF shipment IS NULL THEN
            RAISE EXCEPTION 'Tracking reference belongs to an existing shipment' USING ERRCODE='23514', CONSTRAINT='aviation_tracking_conflict';
        END IF;
        INSERT INTO audit_log(deal_id,actor,action,input)
        VALUES(NEW.id,'fulfillment','tracking_event',jsonb_build_object('shipment_id',shipment,'tracking',evidence.shipment_reference,'status','in_transit'));
    ELSIF NEW.status='delivered' THEN
        SELECT * INTO evidence FROM deal_fulfillment WHERE deal_id=NEW.id;
        IF evidence.delivery_reference IS NULL THEN
            RAISE EXCEPTION 'Delivery evidence required' USING ERRCODE='23514', CONSTRAINT='aviation_delivery_evidence';
        END IF;
        UPDATE shipments SET status='delivered' WHERE deal_id=NEW.id AND tracking_number=evidence.shipment_reference RETURNING id INTO shipment;
        INSERT INTO audit_log(deal_id,actor,action,input)
        VALUES(NEW.id,'fulfillment','tracking_event',jsonb_build_object('shipment_id',shipment,'tracking',evidence.shipment_reference,
            'status','delivered','delivery_reference',evidence.delivery_reference));
    END IF;
    RETURN NEW;
END
$$;
CREATE TRIGGER require_shipping_readiness BEFORE UPDATE OF status ON aviation.deals
FOR EACH ROW EXECUTE FUNCTION aviation.require_shipping_readiness();

CREATE FUNCTION aviation.keep_shipment_tracking()
RETURNS trigger LANGUAGE plpgsql SET search_path = pg_catalog, aviation, pg_temp AS $$
BEGIN
    IF NEW.shipment_reference IS DISTINCT FROM OLD.shipment_reference
        AND EXISTS (SELECT FROM shipments WHERE deal_id=OLD.deal_id AND tracking_number=OLD.shipment_reference) THEN
        RAISE EXCEPTION 'Recorded tracking reference cannot be replaced' USING ERRCODE='23514', CONSTRAINT='aviation_tracking_conflict';
    END IF;
    RETURN NEW;
END
$$;
CREATE TRIGGER keep_shipment_tracking BEFORE UPDATE OF shipment_reference ON aviation.deal_fulfillment
FOR EACH ROW EXECUTE FUNCTION aviation.keep_shipment_tracking();

REVOKE EXECUTE ON FUNCTION aviation.panel_shipping_checklist(bigint), aviation.save_shipping_checklist(bigint,jsonb,text),
    aviation.panel_shipping_documents(bigint), aviation.submit_shipping_document(bigint,jsonb,text),
    aviation.review_shipping_document(bigint,bigint,text,text), aviation.shipping_readiness(bigint),
    aviation.require_shipping_readiness(), aviation.keep_shipment_tracking() FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname='aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_shipping_checklist(bigint), aviation.save_shipping_checklist(bigint,jsonb,text),
            aviation.panel_shipping_documents(bigint), aviation.submit_shipping_document(bigint,jsonb,text),
            aviation.review_shipping_document(bigint,bigint,text,text), aviation.shipping_readiness(bigint) TO aviation_quote;
    END IF;
END
$$;

CREATE FUNCTION aviation.panel_deal_timeline(target_deal bigint, category text, page_offset integer)
RETURNS TABLE (kind text, occurred_at timestamptz, label text, reference text, state text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, aviation, pg_temp
AS $$
    WITH timeline(kind, occurred_at, label, reference, state, entry_id) AS (
        SELECT 'email', NULL::timestamptz, coalesce(email_messages.category,'Email'), gmail_id || ' · thread ' || thread_id,
            CASE WHEN processed THEN 'processed' ELSE 'pending' END, 0::bigint
        FROM email_messages WHERE deal_id=target_deal
        UNION ALL SELECT 'rfq', r.sent_at, 'Supplier RFQ · ' || c.company,
            coalesce(r.invoice_ninja_rfq_id,r.gmail_draft_id,'RFQ ' || r.id), r.status, r.id
        FROM rfqs r JOIN contacts c ON c.id=r.supplier_id WHERE r.deal_id=target_deal
        UNION ALL SELECT 'offer', NULL, 'Supplier offer · ' || c.company,
            concat_ws(' · ', 'Offer ' || o.id, o.currency || ' ' || o.price::text, o.raw_email_id),
            CASE WHEN cardinality(o.review_reasons)>0 THEN 'needs review' ELSE 'recorded' END,o.id
        FROM supplier_quotes o JOIN rfqs r ON r.id=o.rfq_id JOIN contacts c ON c.id=r.supplier_id WHERE r.deal_id=target_deal
        UNION ALL SELECT 'quote', q.export_approved_at, 'Buyer quote v' || q.version,
            concat_ws(' · ',coalesce(q.invoice_ninja_quote_id,'Quote ' || q.id),q.currency || ' ' || q.price::text,q.gmail_draft_id),q.status,q.id
        FROM customer_quotes q WHERE q.deal_id=target_deal
        UNION ALL SELECT 'approval',coalesce(a.decided_at,a.requested_at),replace(a.message_type,'_',' '),a.gmail_draft_id,a.status,a.id
        FROM approvals a WHERE a.deal_id=target_deal
        UNION ALL SELECT 'order',b.verified_at,'Buyer PO',concat_ws(' · ',b.po_number,b.invoice_ninja_invoice_id),'verified',b.id
        FROM buyer_purchase_orders b WHERE b.deal_id=target_deal
        UNION ALL SELECT 'order',s.approved_at,'Supplier PO',coalesce(s.invoice_ninja_purchase_order_id,'Purchase ' || s.id),s.status,s.id
        FROM supplier_purchases s JOIN buyer_purchase_orders b ON b.id=s.buyer_purchase_order_id WHERE b.deal_id=target_deal
        UNION ALL SELECT 'document',coalesce(x.reviewed_at,x.submitted_at),
            x.type || coalesce(' v' || x.version,' · legacy'),coalesce(x.document_reference,'Document ' || x.id),x.review_status,x.id
        FROM documents x WHERE x.deal_id=target_deal
        UNION ALL SELECT 'shipment',NULL,'Shipment',concat_ws(' · ',s.carrier,s.tracking_number),s.status,s.id
        FROM shipments s WHERE s.deal_id=target_deal
        UNION ALL SELECT 'shipment',NULL,'Delivery evidence',f.delivery_reference,'recorded',f.deal_id
        FROM deal_fulfillment f WHERE f.deal_id=target_deal AND f.delivery_reference IS NOT NULL
        UNION ALL SELECT CASE WHEN a.action IN ('qa_tracking_event','tracking_event','fulfillment_updated') THEN 'shipment' ELSE 'activity' END,
            a.occurred_at,replace(a.action,'_',' '),
            CASE WHEN a.action IN ('qa_tracking_event','tracking_event') THEN concat_ws(' · ',a.input->>'event_id',a.input->>'tracking',a.input->>'status',a.input->>'delivery_reference')
                ELSE a.actor END,
            CASE WHEN a.action ~ '(failed|error|rejected)' THEN 'exception' ELSE 'recorded' END,a.id
        FROM audit_log a WHERE a.deal_id=target_deal
    )
    SELECT t.kind,t.occurred_at,t.label,t.reference,t.state FROM timeline t
    WHERE panel_deal_timeline.category IS NULL OR t.kind=panel_deal_timeline.category
        OR (panel_deal_timeline.category='exceptions' AND t.state IN ('needs review','exception','rejected','pending','unreviewed'))
    ORDER BY t.occurred_at DESC NULLS LAST,t.kind,t.entry_id DESC,t.label,t.reference
    LIMIT 51 OFFSET greatest(0,page_offset)
$$;
REVOKE EXECUTE ON FUNCTION aviation.panel_deal_timeline(bigint,text,integer) FROM PUBLIC;
DO $$
BEGIN
    IF EXISTS (SELECT FROM pg_roles WHERE rolname='aviation_quote') THEN
        GRANT EXECUTE ON FUNCTION aviation.panel_deal_timeline(bigint,text,integer) TO aviation_quote;
    END IF;
END
$$;
