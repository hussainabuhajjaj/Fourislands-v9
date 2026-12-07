# Integrations

| System | Boundary |
| --- | --- |
| StockMarket.aero | Use Parts Wanted notifications as intake and preserve the source. Supplier search and RFQ transmission need supported access confirmed with Component Control. Quantum Control with Vendor Quotes is a documented option. Reviewed listings are the interim input. Use approved interfaces and respect login and CAPTCHA controls. |
| Gmail | Google Workspace handles communications. Keep Intake, Buy-Request, Supplier-Quote, PO-Order, Shipping, Needs-Review, and Processed labels. Preserve Gmail IDs and thread linkage. Apply the sending rules in [Safety rules](safety-rules.md). |
| OpenAI | Use strict JSON Schema for classification and extraction. Use a low-cost model for classification and extraction, and reserve a stronger model for customer-facing drafting when warranted. Keep model selection configurable, version prompts, and run regression fixtures. Treat message content as untrusted. Apply [Financial rules](financial-rules.md) for arithmetic. |
| n8n | Use the existing self-hosted Docker instance at `n8n.fourislands.net`. Reuse vetted workflows and scoped credentials. Check whether a workflow is saved or published and distinguish local connector fixtures from authenticated live requests. |
| Invoice Ninja | Use the existing instance at `new.fourislands.net` through the Laravel adapter `app/Services/Aviation/InvoiceNinjaQuotes.php`. Verify and reuse client/vendor mappings and store external document IDs. |
| Drive and carriers | Use the approved Drive folder and carrier integrations when configured. Keep carrier adapters extensible for DHL, FedEx, and UPS. |

See `deploy/aviation-agent/RUNBOOK.md` for setup and `deploy/aviation-agent/README.md` for fixture and runtime cases. Keep operational inputs such as company terms, approved approval-channel settings, and provider credentials in their designated configuration or records.
