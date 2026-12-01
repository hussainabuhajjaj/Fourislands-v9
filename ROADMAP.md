# Aviation roadmap

This file records the current checkpoints. [PLAN.md](PLAN.md) retains the earlier phase history. The [traceability matrix](REQUIREMENTS_TRACEABILITY.md) lists requirements and evidence.

| Phase | Evidence and next checkpoint |
| --- | --- |
| 0–2 · Infrastructure and schema | VPS audit and topology are in the runbook. PostgreSQL migrations 001–022 and isolated fixture suites passed; 023 applied on remote staging 1 December 2026 after a passed restore test. Keep backup, restore, monitoring, and least-privilege checks current before rollout. |
| 3–4 · Intake and sourcing | The linked local run persisted Parts Wanted deal 2, buyer 3, supplier 4, RFQ 2 and offer 2 with their email/thread relationships. It rejected a mismatched sender and deduplicated intake, RFQ and offer replays. Verify an authenticated OpenAI classifier call and supported StockMarket.aero access separately. |
| 5 · Quote and orders | The prior staging database held deal 1 at `quotes_received`, with quote v1, fixture quote ID and Gmail draft ID, and no buyer PO. A local copy resumed that record through quote verification, buyer PO, buyer invoice and supplier PO using Laravel and Invoice Ninja stubs. Replay retained one of each order. The deployed RFQ Laravel update and unpublished n8n change still need live credential checks before enablement. |
| 6 · Fulfillment | Migration 023 gates shipping on the approved checklist, order evidence, latest approved documents, matching certificates and tracking. The custom Blade workspace exposes document versions and the filterable deal timeline. Fresh Deal 3 passed isolated staging; Deal 1 and Deal 2 snapshots stayed unchanged. Staging Deal 9 passed the same gate end to end on 1 December 2026 with labelled placeholder documents. Carrier and Drive automation remain open. |
| 7 · Orchestration | All 11 exports passed independent local n8n fixture runs. Deal 2 passed the linked Laravel and PostgreSQL staging chain. On staging the buyer-quote Gmail draft webhook was acknowledged but produced no n8n execution; investigate before enabling drafts. Operational controls remain open. |
| 8 · Rollout | Agent control (pause, shadow, draft) is built and tested locally in migration 024; staging rollout pending. Verify remaining operational controls, prompt and cost monitoring, and approval gates before shadow mode, draft mode, or any approved sending rollout. |

Latest evidence above comes from prior runs and is scoped to the environments described. See the [aviation test matrix](deploy/aviation-agent/README.md) and [runbook](deploy/aviation-agent/RUNBOOK.md).

The [staging resume runner](deploy/aviation-agent/tests/resume-staging-order.sh) copies a stopped local fixture cluster before running the order and fulfillment steps. The verified copy is `/tmp/fourislands-order-qa.lgQHFW/data` on the test machine. It contains synthetic references only.

The [linked intake runner](deploy/aviation-agent/tests/run-linked-intake.sh) copied that cluster to `/tmp/fourislands-intake-qa.FUlUis/data`. A read-only query after restart confirmed the new deal and draft and the earlier deal's `delivered` status. The linked run used simulated sent-status evidence for the supplier RFQ. The only outgoing calls exercised were fixture drafts and related fixture operations.

The [Deal 2 delivery runner](deploy/aviation-agent/tests/run-staging-deal-2.sh) resumed quote 2 v1 in `/tmp/fourislands-delivery-qa.R2Yne7/data`. Laravel routes and Invoice Ninja stubs verified buyer PO 2, invoice `fixtureDeal2Invoice`, supplier purchase 2, supplier PO `fixtureDeal2SupplierPO`, shipment 1, and document IDs 1–5. Audit records include acceptance 15, buyer PO verification 16, supplier approval 18, checklist 19, and tracking events 21 and 23. The staging test passed 54 assertions, and a PostgreSQL restart confirmed the committed result.

The [shipping workspace runner](deploy/aviation-agent/tests/run-shipping-workspace.sh) applied migration 023 to a private staging copy. Deal 3 reached `delivered` with shipment 2 and three approved fixture documents. The SQL suite covered missing, invalid, expired, mismatched and approved evidence, conflicts, and invalid state transitions. The Laravel admin acceptance test passed 60 assertions.

The 1 December 2026 integration-staging preflight was read-only and made no writes. The existing remote stack is the staging target and its backups run nightly. Migration 023 and its Laravel release are not yet applied there. Migration 023 is transactional through the migration runner. After commit, it has no down migration and new checklist, document-review, and tracking evidence must be accounted for before any backup restore. Restore-test the latest backup, take a fresh one, and verify migration status before applying it.

## Integration-staging inventory

| Component | Location and environment | Database or connection | Status, evidence, and missing requirement |
| --- | --- | --- | --- |
| Laravel | Remote staging release at `/home/froot/public_html`, deployed 2026-11-20. | `APP_ENV=production`, `APP_DEBUG=false`. The aviation connection uses PostgreSQL over TLS. | Aviation deal controller and `index`/`show` views are deployed. The 023 `shipping` and `timeline` views are missing. Deploy the 023 release and relabel the environment as staging with approval. |
| Aviation PostgreSQL | Compose service `postgres` in `/opt/fourislands-aviation`, database `n8n`. | PostgreSQL 16.16, healthy, no host listener on 5432. | Ledger ends at `022_panel_deal_documents.sql`; 023 is pending. Deals are IDs 2–8 with no Deal 1. Nightly backups under `/var/backups/fourislands-aviation` succeeded through `backup-20261201T023002Z`. Restore test of that backup is pending. |
| n8n | Existing stack, editor at `n8n.fourislands.net` behind operator login. | n8n 2.48.7, healthy, `127.0.0.1:5678` only. | Seven workflows are active, including Aviation Intake, quote and PO export drafts, one Apply Verified Supplier Reply and one Supplier RFQ Drafts. Three names have duplicate inactive copies. Decide the test-run state before the synthetic deal. |
| Hosting and SSH | `server.fourislands.net` AlmaLinux/WHM VPS. | Local SSH keys are rejected for `froot`, `n8n`, and `root`. | The 1 December preflight ran read-only in the root WHM Terminal. `docker-command.sh` is not executable; call it through `bash`. |
| OpenAI | Intake workflow calls `api.openai.com/v1/chat/completions`. | n8n credentials `OpenAI account` and `n8n Assistant model` (`openAiApi`). No Laravel OpenAI setting. | Project and key scope are unidentified. Name the test project before an integration run. |
| Gmail | Gmail OAuth nodes and draft endpoints. | n8n credential `Gmail account` (`gmailOAuth2`). Laravel has the draft-webhook URL and token settings. | Mailbox is unidentified. Name the test mailbox and confirm drafts-only scope. |
| Invoice Ninja | `new.fourislands.net` (HTTP 200), used as the default because Laravel sets no Invoice Ninja URL. | Laravel `AVIATION_INVOICE_NINJA_TOKEN` is set; n8n has no Invoice Ninja credential. | Token scope and test company are unverified. |
| Drive and StockMarket.aero | Drive is a planned per-deal storage path. StockMarket.aero has a notification parser and reviewed-listing intake. | No Laravel settings for either. | Optional for the first staging pass. |

Use the existing remote stack for integration staging with synthetic data and drafts only. Build a separate staging stack only if this one cannot meet the preflight. Keep operator endpoints on loopback or behind authentication, keep scheduled and live triggers and all sending under explicit approval, and keep credentials outside git.

Migration 023 requires PostgreSQL and the preceding aviation schema through 022, including documents, fulfillment, orders, and offer review metadata. It installs state guards and restricted functions without a data backfill. The migration runner records it in `aviation_migrations.applied`. A pre-commit failure rolls back the transaction. After commit, use a reviewed corrective migration or an approved restore with a plan for subsequent writes. Verify backup and restore independently before execution.
