# Fourislands Aviation Parts Agent System

This directory holds the n8n and PostgreSQL deployment for the email, RFQ, quotation and shipping agents. See the [VPS plan](../../PLAN.md) for the audit findings and the deployment sequence.

Apache exposes the n8n editor on `n8n.fourislands.net` behind an operator login. Docker publishes n8n on `127.0.0.1:5678` and PostgreSQL is reachable only on the Compose network. The deployment includes backups, an isolated restore test and uptime monitoring.

- [Runbook](RUNBOOK.md)
- [Changelog](CHANGELOG.md)

## Independent workflow tests

From the repository root, run the local fixtures with PostgreSQL 15+, Node.js,
and the installed Composer dependencies. The database runner creates a
disposable PostgreSQL cluster with a private Unix socket, applies the aviation
migrations, loads synthetic records, runs each SQL fixture in its own session,
and stops and removes the cluster on exit. It needs local PostgreSQL server
binaries on the PATH and an OS user allowed to start PostgreSQL.

```sh
bash deploy/aviation-agent/db/test-isolated.sh
node deploy/aviation-agent/intake/test_prepare.js
node deploy/aviation-agent/sourcing/test_workflow.js
node deploy/aviation-agent/feed/test_workflow.js
node deploy/aviation-agent/quote/test_dashboard_draft.js
test_cache=$(mktemp -d)
APP_CONFIG_CACHE="$test_cache/config.php" APP_ROUTES_CACHE="$test_cache/routes.php" vendor/bin/phpunit
rmdir "$test_cache"
```

On Docker Desktop, run `bash deploy/aviation-agent/tests/run-quote-workflows.sh`
to execute all eleven intake, quote, purchasing, and sourcing exports independently in the
same n8n version as production. The runner uses synthetic inputs, a local HTTP stub,
and a disposable n8n container. It checks the outgoing API requests and runs
both buyer draft workflows twice to verify they skip Gmail on replay. This
suite exercises the n8n workflow nodes with fixture triggers and substitutes
local fixture endpoints for the external calls. The sourcing case checks the
approved supplier query parameters, the recipient and content of the unsent
Gmail draft, and the RFQ ID paired with the resulting draft ID. The intake case verifies that an unstructured email
reaches the OpenAI request node with a strict schema and that the resulting
classification reaches the persistence boundary. It uses an OpenAI-compatible
local fixture by default. If a test-project key is injected into the runner's
environment as `FOURISLANDS_TEST_OPENAI_KEY`, the validated synthetic classifier
request goes to OpenAI and its actual response is checked at the persistence
boundary. The fixture key remains on the host, outside n8n. Use the cases
below to verify the original triggers and real service integrations.

Run the following acceptance cases individually in a test n8n instance. Seed
each case at its required deal state so it can run without first executing
another workflow. Use a test mailbox and an Invoice Ninja test company or an
HTTP stub. Use a separate fixture ID per case and replay the same ID within
each case to check for duplicate effects.

| Workflow export | Independent acceptance case |
| --- | --- |
| `intake/workflow.json` | Feed one website inquiry and one marketplace email. Verify part and buyer capture, Gmail label and unsent acknowledgment where eligible, and no duplicate deal on replay. |
| `sourcing/workflow.json` | Seed a deal and eligible supplier listings. Verify quantity and condition matching, one unsent RFQ per eligible supplier, and no duplicate draft on replay. |
| `sourcing/follow-ups.json` | Seed overdue and recent RFQs. Verify the test review inbox receives only the overdue entries. |
| `sourcing/verified-reply.json` | Seed a sent RFQ. Verify a matching reply advances it, and a mismatched sender or thread leaves it unchanged. |
| `quote/supplier-reply-workflow.json` | Submit a verified supplier offer. Confirm structured pricing and terms are linked to the RFQ, with one offer on replay. |
| `quote/supplier-rfq-workflow.json` | Supply the `deal_id` and `rfq_id` of a reviewed RFQ. Check that the agent finds or registers the supplier vendor, creates an unsent RFQ, and reuses the draft on replay. A mismatched deal must return 409 without calling Invoice Ninja. Calls with only `rfq_id` retain the existing mapped-vendor behavior. |
| `quote/workflow.json` | Seed an approved offer with exchange and margin rules. Verify total, currency, and unchanged earlier quote versions. |
| `quote/export-workflow.json` | Seed an approved quote and buyer mapping. Verify the Invoice Ninja ID, matching PDF attachment, and single recorded Gmail draft. |
| `quote/dashboard-gmail-draft-workflow.json` | Trigger an eligible quote from the panel. Verify header rejection, a matching Gmail draft and recorded ID, and no second draft on replay. |
| `quote/purchase-order-workflow.json` | Seed a verified buyer PO against an accepted quote. Validate the matching Invoice Ninja result and replay behavior. |
| `quote/supplier-purchase-workflow.json` | Seed an approved supplier purchase. Verify vendor, price, and currency in the unsent draft and reuse of its ID on replay. |

Also run the panel's invoice and fulfillment actions independently. Verify a
single buyer invoice on replay, rejection of shipment before acknowledgment,
and valid transitions through shipping to delivered. Run one linked deal after
the independent cases pass.
