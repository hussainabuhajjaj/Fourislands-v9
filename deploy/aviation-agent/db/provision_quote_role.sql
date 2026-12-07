BEGIN;

CREATE ROLE aviation_quote NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION;

ALTER FUNCTION aviation.existing_customer_quote(bigint, text) SECURITY DEFINER;
ALTER FUNCTION aviation.quote_margin_input(bigint, bigint, text, integer, bigint) SECURITY DEFINER;
ALTER FUNCTION aviation.record_customer_quote(bigint, bigint, text, jsonb) SECURITY DEFINER;
ALTER FUNCTION aviation.claim_customer_quote_export(bigint) SECURITY DEFINER;
ALTER FUNCTION aviation.record_customer_quote_export(bigint, text) SECURITY DEFINER;
ALTER FUNCTION aviation.claim_customer_quote_gmail(bigint) SECURITY DEFINER;
ALTER FUNCTION aviation.record_customer_quote_gmail(bigint, text) SECURITY DEFINER;
ALTER FUNCTION aviation.customer_quote_export_input(bigint) SECURITY DEFINER;
ALTER FUNCTION aviation.claim_invoice_ninja_client(bigint, text) SECURITY DEFINER;
ALTER FUNCTION aviation.record_invoice_ninja_client(bigint, text, text) SECURITY DEFINER;
ALTER FUNCTION aviation.claim_verified_buyer_po(bigint) SECURITY DEFINER;
ALTER FUNCTION aviation.complete_verified_buyer_po(bigint, text) SECURITY DEFINER;
ALTER FUNCTION aviation.record_verified_supplier_quote(bigint, text, text, text, jsonb) SECURITY DEFINER;

GRANT USAGE ON SCHEMA aviation TO aviation_quote;
GRANT EXECUTE ON FUNCTION
    aviation.existing_customer_quote(bigint, text),
    aviation.quote_margin_input(bigint, bigint, text, integer, bigint),
    aviation.record_customer_quote(bigint, bigint, text, jsonb),
    aviation.claim_customer_quote_export(bigint),
    aviation.record_customer_quote_export(bigint, text),
    aviation.claim_customer_quote_gmail(bigint),
    aviation.record_customer_quote_gmail(bigint, text),
    aviation.customer_quote_export_input(bigint),
    aviation.claim_invoice_ninja_client(bigint, text),
    aviation.record_invoice_ninja_client(bigint, text, text),
    aviation.claim_verified_buyer_po(bigint),
    aviation.complete_verified_buyer_po(bigint, text),
    aviation.record_verified_supplier_quote(bigint, text, text, text, jsonb)
TO aviation_quote;

DO $$
BEGIN
    IF to_regprocedure('aviation.claim_supplier_purchase_export(bigint)') IS NOT NULL THEN
        GRANT EXECUTE ON FUNCTION aviation.claim_supplier_purchase_export(bigint),
            aviation.record_supplier_purchase_export(bigint, text) TO aviation_quote;
    END IF;
    IF to_regprocedure('aviation.claim_supplier_rfq_export(bigint)') IS NOT NULL THEN
        GRANT EXECUTE ON FUNCTION aviation.claim_supplier_rfq_export(bigint),
            aviation.record_supplier_rfq_export(bigint, text) TO aviation_quote;
    END IF;
END
$$;

COMMIT;
